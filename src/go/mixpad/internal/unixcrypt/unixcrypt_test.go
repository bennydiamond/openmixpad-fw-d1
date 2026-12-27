package unixcrypt

import (
	"strings"
	"testing"
)

// The hashes were made with "openssl passwd".
func TestVerifyKnownHashes(t *testing.T) {
	for _, c := range []struct{ password, hash string }{
		{"Hello world!", "$6$saltstring$svn8UoSVapNtMuq1ukKS4tPQd8iKwSMHWjl/O817G3uBnIFNjnQJuesI68u4OTLiBFdcbYEdFCoEOfaS35inz1"},
		{"correct horse battery staple", "$6$abcdefgh$VN7LMkaLOrsMSWYHlf/ovyaWJao3Zm4TBZ4xfZWXb3l5At21Utq1nOJwr6vKh6Wgb2f1irZkd2TDXRV6cwWw51"},
		{"x", "$6$0123456789abcdef$8YztVyzwDEH96nI5J4SMvvvaVH43cm6MjQyfl3gZsAa8rZMsHQVTiLQraFpug5a6xlaOJbzt.7jq8UBJs4F7M1"},
		{strings.Repeat("é", 50), "$6$Zz./$pSfpNFET1E7HwDxANm55KX9hwbRK1jPwOuALIO4c9jBOeZdN0ZM2qqbJm1Ly/dmrjuRhX6QkX/NFTGHXyQEz9/"},
		{"mixpad", "$1$82736451$D4SKnuSj45URRHZiL9UYp."},
		{"a much longer password than sixteen", "$1$ab$BXdgTeubcXY.G0KJweZuF/"},
	} {
		if !Verify(c.password, c.hash) {
			t.Errorf("%q does not match %s", c.password, c.hash)
		}
		if Verify(c.password+"x", c.hash) {
			t.Errorf("another password matches %s", c.hash)
		}
	}
}

func TestVerifyRefusesOtherHashes(t *testing.T) {
	for _, hash := range []string{"", "*", "!", "x", "mixpad", "$5$salt$x", "$6$salt", "$6$rounds=1000$salt$x"} {
		if Verify("mixpad", hash) || Verify("", hash) {
			t.Errorf("a password matches %q", hash)
		}
	}
}

func TestHashSHA512(t *testing.T) {
	a, err := HashSHA512("secret password")
	if err != nil {
		t.Fatal(err)
	}
	b, _ := HashSHA512("secret password")
	if a == b {
		t.Error("the salt is not random")
	}
	if !strings.HasPrefix(a, "$6$") || !Verify("secret password", a) || Verify("other", a) {
		t.Errorf("bad hash %s", a)
	}
}
