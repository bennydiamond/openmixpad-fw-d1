// Package hawords is the device's permanent copy of Home Assistant's English words for the states of its entities
// (src/i18n/ha_words.en.json, layer 0 of docs/architecture/localisation_design.md), with our own English wording over it for a few
// keys (src/i18n/ha_words.en.overrides.json). Both are copied here by scripts/i18n.sh sync, because go:embed cannot reach outside
// the module. It is the Go side of lib/l10n/ha_words.dart and finds a word the same way, so that no state name is typed twice.
package hawords

import (
	"embed"
	"encoding/json"
	"strings"
	"sync"
)

//go:embed data/*.json
var data embed.FS

var (
	once      sync.Once
	words     map[string]string
	overrides map[string]string
)

func load() {
	once.Do(func() {
		words = read("data/ha_words.en.json")
		overrides = read("data/ha_words.en.overrides.json")
	})
}

func read(name string) map[string]string {
	raw, err := data.ReadFile(name)
	if err != nil {
		panic("hawords: " + err.Error())
	}
	var all map[string]string
	if err := json.Unmarshal(raw, &all); err != nil {
		panic("hawords: " + name + ": " + err.Error())
	}
	for k := range all {
		if strings.HasPrefix(k, "_") { // a comment, not a word
			delete(all, k)
		}
	}
	return all
}

// key is the key of the copy that holds a word for value (the device class's first, then the domain's), or "".
func key(domain, deviceClass, attribute, value string) string {
	load()
	if domain == "" || value == "" || value == "unavailable" || value == "unknown" {
		return ""
	}
	if attribute == "state" || attribute == "" {
		if deviceClass != "" {
			if k := "component." + domain + ".entity_component." + deviceClass + ".state." + value; has(k) {
				return k
			}
		}
		if k := "component." + domain + ".entity_component._.state." + value; has(k) {
			return k
		}
		return ""
	}
	if k := "component." + domain + ".entity_component._.state_attributes." + attribute + ".state." + value; has(k) {
		return k
	}
	return ""
}

func has(k string) bool { _, ok := words[k]; return ok }

// Word is the English word for value (a state, or the value of an attribute whose value is a word: `hvac_action`, `action`) of an
// entity of the domain, with our wording where we have chosen one. False when Home Assistant has no word for it.
func Word(domain, deviceClass, attribute, value string) (string, bool) {
	k := key(domain, deviceClass, attribute, value)
	if k == "" {
		return "", false
	}
	if ours, ok := overrides[k]; ok {
		return ours, true
	}
	return words[k], true
}

// StateWord is the word for a state of a domain's entity, else for the same value as the domain's action (`hvac_action` of a
// climate, `action` of a humidifier), which is how those cards word their status.
func StateWord(domain, value string) (string, bool) {
	for _, attribute := range []string{"state", "hvac_action", "action"} {
		if w, ok := Word(domain, "", attribute, value); ok {
			return w, true
		}
	}
	return "", false
}

// BinaryClasses is the wording of on and off of every binary sensor device class Home Assistant has words for.
func BinaryClasses() map[string][2]string {
	load()
	const prefix, mid = "component.binary_sensor.entity_component.", ".state."
	out := map[string][2]string{}
	for k := range words {
		rest, ok := strings.CutPrefix(k, prefix)
		if !ok || !strings.HasSuffix(k, mid+"on") {
			continue
		}
		class := strings.TrimSuffix(rest, mid+"on")
		if class == "_" || strings.Contains(class, ".") {
			continue
		}
		on, _ := Word("binary_sensor", class, "state", "on")
		off, offOK := Word("binary_sensor", class, "state", "off")
		if offOK {
			out[class] = [2]string{on, off}
		}
	}
	return out
}
