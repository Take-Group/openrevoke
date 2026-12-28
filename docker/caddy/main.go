// Caddy as its own release builds it (cmd/caddy/main.go), with the library versions of go.mod
// next to this file: the released binary links libraries with known vulnerabilities.
package main

import (
	caddycmd "github.com/caddyserver/caddy/v2/cmd"

	_ "github.com/caddyserver/caddy/v2/modules/standard"
)

func main() {
	caddycmd.Main()
}
