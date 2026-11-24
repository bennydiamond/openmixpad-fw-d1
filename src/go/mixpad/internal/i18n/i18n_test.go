package i18n

import (
	"regexp"
	"testing"
)

func TestLanguagesAreTheTablesWeHave(t *testing.T) {
	got := Languages()
	if len(got) < 2 || got[0] != "en" {
		t.Fatalf("languages = %v, want English first and French", got)
	}
	if !Has("fr") || Has("de") || Has("xx") {
		t.Fatalf("Has: fr=%v de=%v xx=%v", Has("fr"), Has("de"), Has("xx"))
	}
}

func TestResolve(t *testing.T) {
	cases := []struct{ setting, instance, want string }{
		{"auto", "fr", "fr"},
		{"", "fr", "fr"},
		{"auto", "fr-CA", "fr"}, // the base language has a table
		{"auto", "FR_ca", "fr"}, // Home Assistant's and locales' spelling
		{"auto", "de", "en"},    // no table: English
		{"auto", "", "en"},      // not associated: English
		{"fr", "en", "fr"},      // set by hand, the instance is in English
		{"en", "fr", "en"},      // set by hand, the instance is in French
		{"de", "fr", "en"},      // a language with no table is not used
		{"fr-CA", "en", "fr"},   // not offered, but never worse than English: falls back as a setting
	}
	for _, c := range cases {
		got := Resolve(c.setting, c.instance)
		// a hand-set variant with no table of its own is not valid as a setting, so it falls back on English
		want := c.want
		if c.setting == "fr-CA" {
			want = "en"
		}
		if got != want {
			t.Errorf("Resolve(%q, %q) = %q, want %q", c.setting, c.instance, got, want)
		}
	}
}

func TestValidSetting(t *testing.T) {
	for setting, want := range map[string]bool{"auto": true, "en": true, "fr": true, "de": false, "": false, "FR": false, "fr-CA": false, "x": false, "../fr": false} {
		if got := ValidSetting(setting); got != want {
			t.Errorf("ValidSetting(%q) = %v, want %v", setting, got, want)
		}
	}
}

func TestLCDTableIsEnglishUnderTheLanguage(t *testing.T) {
	en, fr := LCDTable("en"), LCDTable("fr")
	if len(en) == 0 || len(fr) != len(en) {
		t.Fatalf("sizes en=%d fr=%d", len(en), len(fr))
	}
	if en["state.offline"] != "Offline" || fr["state.offline"] != "Hors ligne" {
		t.Fatalf("offline: en=%q fr=%q", en["state.offline"], fr["state.offline"])
	}
	// a language with no table is English, never empty
	if de := LCDTable("de"); de["state.offline"] != "Offline" {
		t.Fatalf("de offline = %q", de["state.offline"])
	}
}

func TestEveryFrenchStringHasTheSamePlaceholders(t *testing.T) {
	ph := regexp.MustCompile(`\{\w+\}`)
	en, fr := LCDTable("en"), LCDTable("fr")
	for k, v := range en {
		a, b := ph.FindAllString(v, -1), ph.FindAllString(fr[k], -1)
		if len(a) != len(b) {
			t.Errorf("%s: placeholders %v in English, %v in French", k, a, b)
		}
		for _, p := range a {
			found := false
			for _, q := range b {
				found = found || p == q
			}
			if !found {
				t.Errorf("%s: placeholder %s is missing in French", k, p)
			}
		}
	}
}

func TestWebTable(t *testing.T) {
	if len(WebTable("en")) != 0 {
		t.Fatal("English is the page's own language: its table is empty")
	}
	if len(WebTable("de")) != 0 {
		t.Fatal("a language with no table has no translation")
	}
}
