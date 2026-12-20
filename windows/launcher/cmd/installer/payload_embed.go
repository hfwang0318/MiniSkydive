//go:build embed_payload

package main

import _ "embed"

//go:embed payload.zip
var embeddedPayload []byte
