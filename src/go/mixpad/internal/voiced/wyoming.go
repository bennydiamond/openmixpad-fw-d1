package voiced

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
)

// Event represents a Wyoming protocol message: a JSON header line,
// optional JSON data bytes (DataLength), and optional binary payload (PayloadLength).
type Event struct {
	Type          string         `json:"type"`
	Version       string         `json:"version,omitempty"`
	Data          map[string]any `json:"data,omitempty"`
	DataLength    int            `json:"data_length,omitempty"`
	PayloadLength int            `json:"payload_length,omitempty"`
	Payload       []byte         `json:"-"`
}

// ReadEvent reads a single Wyoming event from r.
func ReadEvent(r *bufio.Reader) (Event, error) {
	line, err := r.ReadBytes('\n')
	if err != nil {
		return Event{}, err
	}
	var ev Event
	if err := json.Unmarshal(line, &ev); err != nil {
		return Event{}, fmt.Errorf("wyoming header: %w", err)
	}
	if ev.DataLength > 0 {
		if ev.DataLength > 1<<20 {
			return Event{}, fmt.Errorf("wyoming data_length too large: %d", ev.DataLength)
		}
		buf := make([]byte, ev.DataLength)
		if _, err := io.ReadFull(r, buf); err != nil {
			return Event{}, fmt.Errorf("wyoming data: %w", err)
		}
		var extra map[string]any
		if err := json.Unmarshal(buf, &extra); err != nil {
			return Event{}, fmt.Errorf("wyoming data json: %w", err)
		}
		if ev.Data == nil {
			ev.Data = extra
		} else {
			for k, v := range extra {
				ev.Data[k] = v
			}
		}
	}
	if ev.PayloadLength > 0 {
		if ev.PayloadLength > 16<<20 {
			return Event{}, fmt.Errorf("wyoming payload_length too large: %d", ev.PayloadLength)
		}
		ev.Payload = make([]byte, ev.PayloadLength)
		if _, err := io.ReadFull(r, ev.Payload); err != nil {
			return Event{}, fmt.Errorf("wyoming payload: %w", err)
		}
	}
	return ev, nil
}

// WriteEvent writes a single Wyoming event to w in one Write, so that events sent to a connection by several goroutines
// cannot mix.
func WriteEvent(w io.Writer, ev Event) error {
	var dataBytes []byte
	if len(ev.Data) > 0 {
		var err error
		dataBytes, err = json.Marshal(ev.Data)
		if err != nil {
			return err
		}
	}
	hdr := struct {
		Type          string `json:"type"`
		Version       string `json:"version,omitempty"`
		DataLength    int    `json:"data_length,omitempty"`
		PayloadLength int    `json:"payload_length,omitempty"`
	}{
		Type:          ev.Type,
		Version:       ev.Version,
		DataLength:    len(dataBytes),
		PayloadLength: len(ev.Payload),
	}
	if hdr.Version == "" {
		hdr.Version = "1.5.0"
	}
	hb, err := json.Marshal(hdr)
	if err != nil {
		return err
	}
	msg := make([]byte, 0, len(hb)+1+len(dataBytes)+len(ev.Payload))
	msg = append(msg, hb...)
	msg = append(msg, '\n')
	msg = append(msg, dataBytes...)
	msg = append(msg, ev.Payload...)
	_, err = w.Write(msg)
	return err
}

// DescribeInfoEvent builds the Wyoming "info" response describing this satellite.
func DescribeInfoEvent(name, area, wakeWord string) Event {
	if name == "" {
		name = "OpenMixPad Voice Satellite"
	}
	if wakeWord == "" {
		wakeWord = "okay_nabu"
	}
	return Event{
		Type: "info",
		Data: map[string]any{
			"satellite": map[string]any{
				"name":        name,
				"area":        area,
				"description": "OpenMixPad D1 Voice Satellite",
				"installed":   true,
				"version":     "0.1.0",
				"attribution": map[string]any{
					"name": "OpenMixPad",
					"url":  "https://github.com/bennydiamond/openmixpad-fw-d1",
				},
				"has_vad":               true,
				"max_active_wake_words": 1,
				"active_wake_words": []string{
					wakeWord,
				},
			},
		},
	}
}
