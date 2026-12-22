package device

import "testing"

func TestConnectedSSIDIsTheNetworkOnlyWhileConnected(t *testing.T) {
	connected := "bssid=aa:bb:cc:dd:ee:ff\nfreq=2437\nssid=Caf\\xc3\\xa9 Wi-Fi\nid=0\nwpa_state=COMPLETED\nip_address=192.168.1.20\n"
	if got := connectedSSID([]byte(connected)); got != "Café Wi-Fi" {
		t.Fatalf("connected: got %q", got)
	}
	scanning := "wpa_state=SCANNING\nssid=Old network\n"
	if got := connectedSSID([]byte(scanning)); got != "" {
		t.Fatalf("not connected: got %q, want empty", got)
	}
	if got := connectedSSID(nil); got != "" {
		t.Fatalf("no output: got %q, want empty", got)
	}
}
