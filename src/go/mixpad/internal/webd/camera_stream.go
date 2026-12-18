package webd

import (
	"errors"
	"fmt"
	"regexp"
	"strings"
)

// Playing a camera's stream. The screen asks (via mixpad_uid) when a camera card is tapped; mixpad_webd asks Home
// Assistant, through the integration, for the stream's address, because only the integration can request one from
// Home Assistant, and only when it is wanted (each stream costs the Home Assistant host). The integration answers
// with the `ha.stream` command, and the address is played by the device's own video player, the same one
// `/api/media` uses (hardware decoding, with the close button and the 2x zoom and pan).
const cameraStreamType = "application/vnd.apple.mpegurl" // Home Assistant serves HLS

// knownCamera is the name of a camera entity the device has been told about (so one in the allowlist), or false.
func (s *Server) knownCamera(id string) (name string, ok bool) {
	if !isCameraEntity(id) {
		return "", false
	}
	s.haEntitiesMu.RLock()
	defer s.haEntitiesMu.RUnlock()
	e, ok := s.haEntities[id]
	if !ok {
		return "", false
	}
	return strings.TrimSpace(e.Name), true
}

var cameraEntityPattern = regexp.MustCompile(`(?i)\b(camera\.[a-z0-9_]+)\b`)

// matchMediaEntityID infers an allowlisted camera or media_player entity_id from a play_media
// URL/media_content_id or unambiguous media_title when the caller did not supply media_entity_id.
func (s *Server) matchMediaEntityID(mediaContentID, mediaTitle string) string {
	s.haEntitiesMu.RLock()
	defer s.haEntitiesMu.RUnlock()
	if len(s.haEntities) == 0 {
		return ""
	}

	content := strings.TrimSpace(mediaContentID)
	if content != "" {
		lower := strings.ToLower(content)
		const msPrefix = "media-source://camera/"
		if idx := strings.Index(lower, msPrefix); idx >= 0 {
			rest := lower[idx+len(msPrefix):]
			if end := strings.IndexAny(rest, "?#/"); end >= 0 {
				rest = rest[:end]
			}
			if rest != "" {
				cand := rest
				if !strings.HasPrefix(cand, "camera.") {
					cand = "camera." + cand
				}
				if _, ok := s.haEntities[cand]; ok && isCameraEntity(cand) {
					return cand
				}
			}
		}
		for _, m := range cameraEntityPattern.FindAllStringSubmatch(lower, -1) {
			if len(m) > 1 {
				cand := m[1]
				if _, ok := s.haEntities[cand]; ok && isCameraEntity(cand) {
					return cand
				}
			}
		}
	}

	title := strings.TrimSpace(mediaTitle)
	if title == "" {
		return ""
	}
	var matched string
	for id, e := range s.haEntities {
		if !isCameraEntity(id) && !strings.HasPrefix(id, "media_player.") {
			continue
		}
		if strings.EqualFold(strings.TrimSpace(e.Name), title) {
			if matched != "" {
				return "" // ambiguous friendly name
			}
			matched = id
		}
	}
	return matched
}

// requestCameraStream asks the connected Home Assistant integration for the stream address of a camera.
func (s *Server) requestCameraStream(id string) {
	id = strings.TrimSpace(id)
	if _, ok := s.knownCamera(id); !ok {
		s.o.Log.Printf("warn: camera stream requested for %q, which is not a camera in the allowlist", id)
		return
	}
	link, _ := s.haLink()
	conns := s.ha.connectionsOf(link)
	if link == "" || len(conns) == 0 {
		s.o.Log.Printf("warn: camera stream of %s requested but Home Assistant is not connected", id)
		return
	}
	for _, c := range conns {
		_ = c.writeJSON(map[string]any{"type": "ha_request_stream", "data": map[string]any{"entity_id": id}})
	}
}

// playCameraStream plays the stream the integration found for a camera, or logs why there is none. The address is
// resolved against the Home Assistant host only, so a message cannot make the device play anything else.
func (s *Server) playCameraStream(id, rawURL, failure string) (any, error) {
	id = strings.TrimSpace(id)
	name, ok := s.knownCamera(id)
	if !ok {
		return nil, fmt.Errorf("%q is not a camera in the allowlist", id)
	}
	if strings.TrimSpace(failure) != "" {
		s.o.Log.Printf("info: no stream for %s: %s", id, failure)
		return map[string]any{"played": false}, nil
	}
	u := s.picBase.resolve(rawURL)
	if u == "" {
		return nil, errors.New("stream address refused: it is not on the Home Assistant host")
	}
	// The player is given the stream through the local proxy (see hls_proxy.go), not Home Assistant's address.
	local, err := s.localHLSURL(u)
	if err != nil {
		return nil, err
	}
	if name == "" {
		name = id
	}
	if _, err := s.executeMediaCommand(wsCommand{
		Action:           "play_media",
		MediaContentID:   local,
		MediaContentType: cameraStreamType,
		MediaEntityID:    id,
		MediaTitle:       name,
	}); err != nil {
		return nil, fmt.Errorf("could not start the video player: %w", err)
	}
	s.o.Log.Printf("info: playing the stream of %s", id)
	return map[string]any{"played": true}, nil
}
