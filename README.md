# fm-shim

A minimal HTTP shim that exposes Apple's on-device `FoundationModels` framework as a local OpenAI-compatible API endpoint.
It lets any tool that speaks the OpenAI chat format use the on-device model without a network call or API key.


## Requirements

- macOS 26+ (FoundationModels framework)
- Xcode command line tools (`swiftc`)


## How it works

`fm-shim` listens on `127.0.0.1:11435` and accepts POST requests with an OpenAI-style `messages` array.
It forwards the prompt to the on-device model via `LanguageModelSession` and returns the response in OpenAI chat completion format.

The server is bound to loopback only — it cannot be reached from the network.


## Build & install

```sh
# Build the binary
make build

# Install binary + launchd plist and start the service
make install
```

`make install` will:
1. Copy the binary to `~/.fm-shim/fm-shim`
2. Write the launchd plist to `~/Library/LaunchAgents/com.<user>.fm-shim.plist`
3. Register and start the service via `launchctl bootstrap`


## Uninstall

```sh
make uninstall
```

Stops the service, removes the plist and the binary. The `~/.fm-shim` directory is removed only if empty.


## Verify it's running

```sh
# Check the service is registered and running
launchctl print gui/$(id -u)/com.$(whoami).fm-shim

# Check the port is open
lsof -i :11435

# Send a test request
curl -s http://127.0.0.1:11435/v1 \
  -H "Content-Type: application/json" \
  -d '{"messages":[{"role":"user","content":"hello"}]}'
```


## Logs

```sh
tail -f ~/.fm-shim/fm-shim.log
```


## Add to pi.dev

In your `models.json` file, add:

```json
{
    "providers": {
        "local-intelligence": {
            "baseUrl": "http://127.0.0.1:11435/v1",
            "api": "openai-completions",
            "apiKey": "ollama",
            "compat": {
                "supportsDeveloperRole": false,
                "supportsReasoningEffort": false
            },
            "models": [{ "id": "local-intelligence" }]
        }
    }
}
```


## Credits

This solution is based on https://blog.gluendo.com/fr/blog/llm-local-prive-mac-apple-silicon/
