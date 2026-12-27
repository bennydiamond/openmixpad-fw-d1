// Package unixcrypt computes the password hashes of /etc/shadow: SHA-512 crypt ($6$), which the web console writes, and
// MD5 crypt ($1$), only to recognise a password set by provisioning. The build has no network to fetch a library.
package unixcrypt

import (
	"crypto/md5"
	"crypto/rand"
	"crypto/sha512"
	"crypto/subtle"
	"strings"
)

const (
	alphabet     = "./0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
	sha512Rounds = 5000 // the default of the format, which a hash then does not mention
	saltLen      = 16
)

// HashSHA512 hashes a password with a random salt.
func HashSHA512(password string) (string, error) {
	salt := make([]byte, saltLen)
	if _, err := rand.Read(salt); err != nil {
		return "", err
	}
	for i := range salt {
		salt[i] = alphabet[salt[i]&0x3f]
	}
	return sha512Crypt([]byte(password), salt), nil
}

// Verify reports whether a password matches a $6$ (default rounds) or $1$ hash. Any other hash matches nothing.
func Verify(password, hash string) bool {
	parts := strings.Split(hash, "$")
	if len(parts) != 4 || parts[0] != "" {
		return false
	}
	var got string
	switch parts[1] {
	case "6":
		got = sha512Crypt([]byte(password), []byte(parts[2]))
	case "1":
		got = md5Crypt([]byte(password), []byte(parts[2]))
	default:
		return false
	}
	return subtle.ConstantTimeCompare([]byte(got), []byte(hash)) == 1
}

// repeatTo returns the first n bytes of b repeated.
func repeatTo(b []byte, n int) []byte {
	out := make([]byte, 0, n+len(b))
	for len(out) < n {
		out = append(out, b...)
	}
	return out[:n]
}

// encode24 appends n characters for three bytes, lowest bits first.
func encode24(dst []byte, b2, b1, b0 byte, n int) []byte {
	v := uint(b2)<<16 | uint(b1)<<8 | uint(b0)
	for ; n > 0; n-- {
		dst = append(dst, alphabet[v&0x3f])
		v >>= 6
	}
	return dst
}

// sha512Crypt follows https://www.akkadia.org/drepper/SHA-crypt.txt.
func sha512Crypt(key, salt []byte) string {
	if len(salt) > saltLen {
		salt = salt[:saltLen]
	}
	h := sha512.New()
	h.Write(key)
	h.Write(salt)
	h.Write(key)
	b := h.Sum(nil)

	h.Reset()
	h.Write(key)
	h.Write(salt)
	h.Write(repeatTo(b, len(key)))
	for n := len(key); n > 0; n >>= 1 {
		if n&1 != 0 {
			h.Write(b)
		} else {
			h.Write(key)
		}
	}
	a := h.Sum(nil)

	h.Reset()
	for range key {
		h.Write(key)
	}
	p := repeatTo(h.Sum(nil), len(key))
	h.Reset()
	for i := 0; i < 16+int(a[0]); i++ {
		h.Write(salt)
	}
	s := repeatTo(h.Sum(nil), len(salt))

	sum := a
	for i := range sha512Rounds {
		h.Reset()
		if i&1 != 0 {
			h.Write(p)
		} else {
			h.Write(sum)
		}
		if i%3 != 0 {
			h.Write(s)
		}
		if i%7 != 0 {
			h.Write(p)
		}
		if i&1 != 0 {
			h.Write(sum)
		} else {
			h.Write(p)
		}
		sum = h.Sum(nil)
	}

	out := append([]byte("$6$"), salt...)
	out = append(out, '$')
	x, y, z := 0, 21, 42
	for range 21 {
		out = encode24(out, sum[x], sum[y], sum[z], 4)
		x, y, z = y+1, z+1, x+1
	}
	return string(encode24(out, 0, 0, sum[63], 2))
}

func md5Crypt(key, salt []byte) string {
	if len(salt) > 8 {
		salt = salt[:8]
	}
	h := md5.New()
	h.Write(key)
	h.Write(salt)
	h.Write(key)
	b := h.Sum(nil)

	h.Reset()
	h.Write(key)
	h.Write([]byte("$1$"))
	h.Write(salt)
	h.Write(repeatTo(b, len(key)))
	for n := len(key); n > 0; n >>= 1 {
		if n&1 != 0 {
			h.Write([]byte{0})
		} else {
			h.Write(key[:1])
		}
	}
	sum := h.Sum(nil)
	for i := range 1000 {
		h.Reset()
		if i&1 != 0 {
			h.Write(key)
		} else {
			h.Write(sum)
		}
		if i%3 != 0 {
			h.Write(salt)
		}
		if i%7 != 0 {
			h.Write(key)
		}
		if i&1 != 0 {
			h.Write(sum)
		} else {
			h.Write(key)
		}
		sum = h.Sum(nil)
	}

	out := append([]byte("$1$"), salt...)
	out = append(out, '$')
	for _, t := range [][3]int{{0, 6, 12}, {1, 7, 13}, {2, 8, 14}, {3, 9, 15}, {4, 10, 5}} {
		out = encode24(out, sum[t[0]], sum[t[1]], sum[t[2]], 4)
	}
	return string(encode24(out, 0, 0, sum[11], 2))
}
