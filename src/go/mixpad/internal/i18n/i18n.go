// Package i18n is the device's own translations (docs/architecture/localisation_design.md, layer 2): one table of strings per
// language, embedded in the binaries, and how a language setting ("auto" or a code) becomes the language actually used.
//
// The tables are written in src/i18n and copied here by scripts/i18n.sh sync (go:embed cannot reach outside the module); the
// check of that script fails when the copy differs. The LCD's strings are keyed by name (`todo.overdue`); the web console's
// are keyed by their English text (gettext style, web.<language>.json), because the page keeps its English at its source.
package i18n

import (
	"embed"
	"encoding/json"
	"regexp"
	"sort"
	"strings"
	"sync"
)

//go:embed data/*.json
var data embed.FS

// Default is the language everything falls back on, and the one the device is built in.
const Default = "en"

// Auto is the setting that follows the Home Assistant instance's language.
const Auto = "auto"

var codeRe = regexp.MustCompile(`^[a-z]{2,3}(-[a-z0-9]{2,8})?$`)

var (
	once      sync.Once
	languages []string
	lcd       map[string]map[string]string
	web       map[string]map[string]string
)

func load() {
	once.Do(func() {
		lcd = map[string]map[string]string{}
		web = map[string]map[string]string{}
		entries, _ := data.ReadDir("data")
		for _, e := range entries {
			name := strings.TrimSuffix(e.Name(), ".json")
			raw, err := data.ReadFile("data/" + e.Name())
			if err != nil {
				continue
			}
			var table map[string]string
			if json.Unmarshal(raw, &table) != nil {
				continue
			}
			if lang, ok := strings.CutPrefix(name, "web."); ok {
				web[lang] = table
			} else {
				lcd[name] = table
				languages = append(languages, name)
			}
		}
		sort.Slice(languages, func(i, j int) bool {
			if languages[i] == Default || languages[j] == Default {
				return languages[i] == Default
			}
			return languages[i] < languages[j]
		})
	})
}

// Languages are the languages the device has a table for, English first.
func Languages() []string {
	load()
	return append([]string(nil), languages...)
}

// Normalize lower-cases a language code and turns an underscore into a hyphen (Home Assistant writes `pt-BR`, locales `pt_BR`).
func Normalize(code string) string {
	return strings.ReplaceAll(strings.ToLower(strings.TrimSpace(code)), "_", "-")
}

// Has reports whether the device has a table for the language (a code as Normalize writes it).
func Has(lang string) bool {
	load()
	_, ok := lcd[lang]
	return ok
}

// ValidSetting reports whether a stored language setting is acceptable: "auto", or a language the device has a table for.
func ValidSetting(setting string) bool {
	return setting == Auto || (codeRe.MatchString(setting) && Has(setting))
}

// Resolve is the language to use for a setting and the language of the Home Assistant instance (empty when the device is not
// associated). A language set by hand is used as it is; "auto" follows the instance: its exact code if the device has that
// table (`pt-br`), else its base (`pt`), else English.
func Resolve(setting, instance string) string {
	setting = Normalize(setting)
	if setting != "" && setting != Auto {
		if Has(setting) {
			return setting
		}
		return Default
	}
	inst := Normalize(instance)
	if inst == "" {
		return Default
	}
	if Has(inst) {
		return inst
	}
	if base, _, ok := strings.Cut(inst, "-"); ok && Has(base) {
		return base
	}
	return Default
}

// LCDTable is the table the UI is given: the language's strings over English, so a key the language lacks reads in English.
func LCDTable(lang string) map[string]string {
	load()
	out := make(map[string]string, len(lcd[Default]))
	for k, v := range lcd[Default] {
		out[k] = v
	}
	if lang != Default {
		for k, v := range lcd[lang] {
			out[k] = v
		}
	}
	return out
}

// WebTable is the web console's translation of its own English texts into the language (empty for English, which the page is
// written in, and for a language with no table).
func WebTable(lang string) map[string]string {
	load()
	if lang == Default {
		return map[string]string{}
	}
	out := make(map[string]string, len(web[lang]))
	for k, v := range web[lang] {
		out[k] = v
	}
	return out
}
