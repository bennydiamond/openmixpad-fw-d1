package webd

import "time"

var sensorFrameInterval = 5 * time.Second

// sensorHub collects the sensor frame once per interval and hands the same frame to every WebSocket connection. It
// runs only while a connection is subscribed.
type sensorHub struct {
	subs map[chan map[string]any]struct{}
	stop chan struct{}
}

// subscribeSensors returns a channel that receives each sensor frame, and the function that ends the subscription.
// A frame the connection has not taken by the next one is replaced.
func (s *Server) subscribeSensors() (<-chan map[string]any, func()) {
	ch := make(chan map[string]any, 1)
	s.sensorMu.Lock()
	if s.sensors.subs == nil {
		s.sensors.subs = make(map[chan map[string]any]struct{})
	}
	s.sensors.subs[ch] = struct{}{}
	if s.sensors.stop == nil {
		s.sensors.stop = make(chan struct{})
		go s.runSensorFrames(s.sensors.stop)
	}
	s.sensorMu.Unlock()
	return ch, func() {
		s.sensorMu.Lock()
		delete(s.sensors.subs, ch)
		if len(s.sensors.subs) == 0 && s.sensors.stop != nil {
			close(s.sensors.stop)
			s.sensors.stop = nil
		}
		s.sensorMu.Unlock()
	}
}

func (s *Server) runSensorFrames(stop <-chan struct{}) {
	t := time.NewTicker(sensorFrameInterval)
	defer t.Stop()
	for {
		select {
		case <-stop:
			return
		case <-t.C:
		}
		frame := s.collectSensors()
		s.sensorMu.Lock()
		select {
		case <-stop:
			s.sensorMu.Unlock()
			return
		default:
		}
		for ch := range s.sensors.subs {
			select {
			case <-ch:
			default:
			}
			ch <- frame
		}
		s.sensorMu.Unlock()
	}
}
