package webd

import (
	"encoding/json"
	"net/http"
	"strings"

	"mixpad/internal/i18n"
)

// The languages of the LCD and of the web console (docs/architecture/localisation_design.md): each is a setting in the `locale`
// configuration namespace, "auto" (follow the Home Assistant instance's language, kept in ha_link.instance_language) or a language
// the device has a table for.

// instanceLanguage is the language of the Home Assistant instance the device is associated with ("" when it is not).
func (s *Server) instanceLanguage() string {
	if s.dev == nil {
		return ""
	}
	vals, _ := s.dev.GetConfigNamespace("ha_link")
	if strings.TrimSpace(vals["instance_id"]) == "" {
		return ""
	}
	return vals["instance_language"]
}

// localeState is what GET /api/locale says: the instance's language, the languages the device has tables for, and for each of the
// LCD and the web console the setting and the language it comes to.
func (s *Server) localeState() map[string]any {
	setting := map[string]string{"language_lcd": i18n.Auto, "language_web": i18n.Auto}
	if s.dev != nil {
		vals, _ := s.dev.GetConfigNamespace("locale")
		for k := range setting {
			if v := vals[k]; v != "" {
				setting[k] = v
			}
		}
	}
	inst := s.instanceLanguage()
	return map[string]any{
		"instance_language": inst,
		"languages":         i18n.Languages(),
		"lcd":               map[string]string{"setting": setting["language_lcd"], "language": i18n.Resolve(setting["language_lcd"], inst)},
		"web":               map[string]string{"setting": setting["language_web"], "language": i18n.Resolve(setting["language_web"], inst)},
	}
}

// remembersInstanceLanguage keeps the instance's language (from ha.locale) with the association, so that "auto" is right at the next
// boot before Home Assistant has reconnected. Only a language code, never any word Home Assistant sent.
func (s *Server) rememberInstanceLanguage(lang string) {
	lang = strings.TrimSpace(lang)
	if s.dev == nil || lang == "" {
		return
	}
	link, _ := s.dev.GetConfigNamespace("ha_link")
	if strings.TrimSpace(link["instance_id"]) == "" || link["instance_language"] == lang {
		return
	}
	if err := s.dev.SetConfigNamespace("ha_link", map[string]string{"instance_language": lang}); err != nil {
		s.o.Log.Printf("warning: could not keep the instance language: %v", err)
	}
}

// GET /api/locale
func (s *Server) handleLocale(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, s.localeState())
}

// GET /api/i18n/web/<language>: the web console's translation of its own English texts (empty for English).
func (s *Server) handleI18NWeb(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	lang := strings.TrimPrefix(r.URL.Path, "/api/i18n/web/")
	if !i18n.Has(lang) {
		writeError(w, http.StatusNotFound, "no table for that language")
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-cache")
	b, _ := json.Marshal(map[string]any{"language": lang, "strings": i18n.WebTable(lang)})
	_, _ = w.Write(b)
}
