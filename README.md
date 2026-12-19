# Underclock

A Nix based local LLM stack for 32-64 GB Intel system, optimized for AVX512.
Wraps [llama-modchip](github.com/synchopate/llama-modchip),
[pi](https://pi.dev/) and [nono](https://nono.sh/).

# Getting started

Requires nix with flakes enabled.

```bash
$ nix develop
Underclock devShell ready (llama-modchip | 32-64GB RAM)
1) underclock-init     (init nono, pi and models dir)
2) underclock-fetch    (download Qwen4 trunk + engram)
3) underclock-switch   (links active.gguf)
4) underclock-server   (start llama-server in the foreground)
5) underclock-pi       (start pi session)
```

Will drop you in a devshell with `llama-modchip` and `pi`.

On first actionation run

```bash
$ underclock-init 
$ underclock-fetch
$ underclock-switch
```

Setup a local environemnt with Qwen4 (default), pi and nono-enforced netwrok
restriction.

# Run

`underclock-server` will start `llama-server` in the foreground, `underlock-pi`
will start a `pi` session hooked up with the local stack.

# License

Copyright 2026 Gabriele Modena (gmodena@pm.me)

Licensed under the [Apache License, Version 2.0](LICENSE).
