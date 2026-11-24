package webd

import (
	"encoding/json"
	"net/http"
	"strings"
	"testing"
)

func getJSON(t *testing.T, url string, into any) int {
	t.Helper()
	resp, err := http.Get(url)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if into != nil && resp.StatusCode == http.StatusOK {
		if err := json.NewDecoder(resp.Body).Decode(into); err != nil {
			t.Fatal(err)
		}
	}
	return resp.StatusCode
}

type localeView struct {
	InstanceLanguage string   `json:"instance_language"`
	Languages        []string `json:"languages"`
	LCD              struct{ Setting, Language string }
	Web              struct{ Setting, Language string }
}

func TestLocaleFollowsTheInstanceUntilSetByHand(t *testing.T) {
	r := newHARig(t)
	ha := r.dial()
	defer ha.Close()

	var v localeView
	if st := getJSON(t, r.ts.URL+"/api/locale", &v); st != 200 {
		t.Fatalf("GET /api/locale = %d", st)
	}
	if v.LCD.Setting != "auto" || v.LCD.Language != "en" || v.InstanceLanguage != "" || len(v.Languages) < 2 || v.Languages[0] != "en" {
		t.Fatalf("a new device speaks English: %+v", v)
	}

	r.call(ha, map[string]any{"cmd": "ha.associate", "instance_id": "ha-1", "instance_name": "Home"})
	res := r.call(ha, map[string]any{"cmd": "ha.locale", "locale": map[string]any{"language": "fr", "country": "CA"}})
	if ok, _ := res["ok"].(bool); !ok {
		t.Fatalf("ha.locale: %v", res)
	}
	// the instance's language is kept with the association, so that auto is right at the next boot
	link, _ := r.mock.GetConfigNamespace("ha_link")
	if link["instance_language"] != "fr" {
		t.Fatalf("ha_link = %v", link)
	}
	getJSON(t, r.ts.URL+"/api/locale", &v)
	if v.InstanceLanguage != "fr" || v.LCD.Language != "fr" || v.Web.Language != "fr" {
		t.Fatalf("auto follows the instance: %+v", v)
	}

	// set by hand: the LCD in English while the instance is French; the console follows
	_ = r.mock.SetConfigNamespace("locale", map[string]string{"language_lcd": "en"})
	getJSON(t, r.ts.URL+"/api/locale", &v)
	if v.LCD.Setting != "en" || v.LCD.Language != "en" || v.Web.Language != "fr" {
		t.Fatalf("a setting by hand wins for its own surface only: %+v", v)
	}

	// a language the device has no table for gives English under auto
	r.call(ha, map[string]any{"cmd": "ha.locale", "locale": map[string]any{"language": "de"}})
	_ = r.mock.SetConfigNamespace("locale", map[string]string{"language_lcd": "auto"})
	getJSON(t, r.ts.URL+"/api/locale", &v)
	if v.InstanceLanguage != "de" || v.LCD.Language != "en" {
		t.Fatalf("no table for de: %+v", v)
	}

	// dissociating forgets the instance's language
	if err := r.s.haClear(); err != nil {
		t.Fatal(err)
	}
	link, _ = r.mock.GetConfigNamespace("ha_link")
	if link["instance_language"] != "" {
		t.Fatalf("ha_link after clearing = %v", link)
	}
}

func TestWebTableIsServedForALanguageWeHave(t *testing.T) {
	r := newHARig(t)
	var out struct {
		Language string
		Strings  map[string]string
	}
	if st := getJSON(t, r.ts.URL+"/api/i18n/web/fr", &out); st != 200 || out.Language != "fr" {
		t.Fatalf("fr: status %d, %+v", st, out)
	}
	var en struct {
		Strings map[string]string
	}
	if st := getJSON(t, r.ts.URL+"/api/i18n/web/en", &en); st != 200 || len(en.Strings) != 0 {
		t.Fatalf("English is the page's own language: status %d, %d strings", st, len(en.Strings))
	}
	for _, bad := range []string{"de", "xx", "..%2Ffr", "FR"} {
		if st := getJSON(t, r.ts.URL+"/api/i18n/web/"+bad, nil); st != http.StatusNotFound {
			t.Errorf("/api/i18n/web/%s = %d, want 404", bad, st)
		}
	}
}

func TestTheTranslatorIsServedWithThePage(t *testing.T) {
	r := newHARig(t)
	for _, path := range []string{"/i18n.js", "/"} {
		resp, err := http.Get(r.ts.URL + path)
		if err != nil {
			t.Fatal(err)
		}
		body := make([]byte, 1<<20)
		n, _ := resp.Body.Read(body)
		resp.Body.Close()
		text := string(body[:n])
		if resp.StatusCode != 200 {
			t.Fatalf("%s = %d", path, resp.StatusCode)
		}
		if path == "/i18n.js" && !strings.Contains(text, "/api/i18n/web/") {
			t.Fatalf("/i18n.js is not the translator: %.80s", text)
		}
		if path == "/" && !strings.Contains(text, `src="/i18n.js"`) {
			t.Fatal("the page does not load the translator")
		}
	}
}
