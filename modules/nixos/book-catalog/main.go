// Read-only OPDS feeds and finished media on a systemd-owned Unix socket.
// The publisher lives elsewhere. Nothing here parses EPUBs or generates audio.
package main

import (
	"log"
	"net"
	"net/http"
	"os"
	"path"
	"regexp"
	"strings"
	"syscall"
	"time"
)

var media = regexp.MustCompile("^[0-9a-f]{64}[.](epub|mp3|m4b)$")

func contentType(name string) string {
	switch name {
	case "catalog.xml":
		return "application/atom+xml;profile=opds-catalog;kind=navigation"
	case "books.xml", "read-along.xml", "audiobooks.xml":
		return "application/atom+xml;profile=opds-catalog;kind=acquisition"
	}
	if !media.MatchString(name) {
		return ""
	}
	switch path.Ext(name) {
	case ".epub":
		return "application/epub+zip"
	case ".mp3":
		return "audio/mpeg"
	case ".m4b":
		return "audio/mp4"
	}
	return ""
}

// Only ever open a single basename. Reject symlinks even on replacement,
// and don't hang on a FIFO accidentally published as a regular file.
func openFile(name string) (*os.File, os.FileInfo) {
	f, err := os.OpenFile(name, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return nil, nil
	}
	info, err := f.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() == 0 {
		f.Close()
		return nil, nil
	}
	return f, info
}

// Bound open media descriptors even for clients that stop reading. Feed
// requests use no slot, so they remain available during a long download.
var transfers = make(chan struct{}, 16)

func serve(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "private, no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Content-Security-Policy", "default-src 'none'; frame-ancestors 'none'")
	if r.Method != "GET" && r.Method != "HEAD" {
		w.Header().Set("Allow", "GET, HEAD")
		http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
		return
	}
	name := strings.TrimPrefix(r.URL.Path, "/")
	if name == "" {
		name = "catalog.xml"
	}
	kind := contentType(name)
	if kind == "" {
		http.NotFound(w, r)
		return
	}
	if media.MatchString(name) {
		select {
		case transfers <- struct{}{}:
			defer func() { <-transfers }()
		default:
			w.Header().Set("Retry-After", "5")
			http.Error(w, "Try again later", http.StatusServiceUnavailable)
			return
		}
	}
	f, info := openFile(name)
	if f == nil {
		http.NotFound(w, r)
		return
	}
	defer f.Close()
	w.Header().Set("Content-Type", kind)
	if media.MatchString(name) {
		// The publisher names immutable media by the SHA-256 of the file.
		w.Header().Set("ETag", "\""+name+"\"")
	}
	http.ServeContent(w, r, name, info.ModTime(), f)
}

func main() {
	listener, err := net.FileListener(os.Stdin)
	if err != nil {
		log.Fatal(err)
	}
	os.Stdin.Close()
	if listener.Addr().Network() != "unix" {
		log.Fatal("expected Unix socket")
	}
	server := http.Server{
		DisableGeneralOptionsHandler: true,
		Handler:                      http.HandlerFunc(serve),
		MaxHeaderBytes:               16384,
		ReadHeaderTimeout:            10 * time.Second,
		IdleTimeout:                  60 * time.Second,
	}
	log.Fatal(server.Serve(listener))
}
