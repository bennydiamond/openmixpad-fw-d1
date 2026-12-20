package webd

import (
	"io"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

const (
	voiceUserModelsDir = "/userdata/wakewords"
	voiceOEMModelsDir  = "/oem/wakewords"
	voiceMaxModelBytes = 2 << 20 // 2 MiB
)

type voiceModelEntry struct {
	Name   string `json:"name"`
	Source string `json:"source"`
	Size   int64  `json:"size"`
}

func (s *Server) handleVoiceStatus(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	writeJSON(w, http.StatusOK, s.dev.GetVoiceStatus())
}

func (s *Server) handleVoiceModels(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet:
		seen := make(map[string]voiceModelEntry)
		scan := func(dir, source string) {
			entries, err := os.ReadDir(dir)
			if err != nil {
				return
			}
			for _, e := range entries {
				if e.IsDir() || !strings.HasSuffix(e.Name(), ".tflite") {
					continue
				}
				name := strings.TrimSuffix(e.Name(), ".tflite")
				if _, exists := seen[name]; exists {
					continue
				}
				info, err := e.Info()
				var sz int64
				if err == nil {
					sz = info.Size()
				}
				seen[name] = voiceModelEntry{Name: name, Source: source, Size: sz}
			}
		}
		scan(voiceUserModelsDir, "custom")
		scan(voiceOEMModelsDir, "builtin")
		out := make([]voiceModelEntry, 0, len(seen))
		for _, m := range seen {
			out = append(out, m)
		}
		sort.Slice(out, func(i, j int) bool { return out[i].Name < out[j].Name })
		writeJSON(w, http.StatusOK, map[string]any{"models": out})

	case http.MethodPost:
		r.Body = http.MaxBytesReader(w, r.Body, voiceMaxModelBytes+4096)
		if err := r.ParseMultipartForm(voiceMaxModelBytes + 4096); err != nil {
			writeError(w, http.StatusBadRequest, "invalid multipart upload")
			return
		}
		file, hdr, err := r.FormFile("model")
		if err != nil {
			writeError(w, http.StatusBadRequest, "model file field is required")
			return
		}
		defer file.Close()
		base := filepath.Base(strings.TrimSpace(hdr.Filename))
		if !strings.HasSuffix(base, ".tflite") || len(base) <= len(".tflite") {
			writeError(w, http.StatusBadRequest, "model filename must end with .tflite")
			return
		}
		if err := os.MkdirAll(voiceUserModelsDir, 0o755); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		data, err := io.ReadAll(io.LimitReader(file, voiceMaxModelBytes+1))
		if err != nil || int64(len(data)) > voiceMaxModelBytes {
			writeError(w, http.StatusBadRequest, "model exceeds 2 MB limit")
			return
		}
		dst := filepath.Join(voiceUserModelsDir, base)
		if err := os.WriteFile(dst, data, 0o644); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		name := strings.TrimSuffix(base, ".tflite")
		writeJSON(w, http.StatusOK, map[string]any{"ok": true, "name": name})

	case http.MethodDelete:
		name := filepath.Base(strings.TrimSpace(r.URL.Query().Get("name")))
		if name == "" || name == "." || name == ".." {
			writeError(w, http.StatusBadRequest, "name is required")
			return
		}
		if !strings.HasSuffix(name, ".tflite") {
			name += ".tflite"
		}
		target := filepath.Join(voiceUserModelsDir, name)
		if err := os.Remove(target); err != nil {
			writeError(w, http.StatusNotFound, "custom model not found")
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})

	default:
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}
