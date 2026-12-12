#!/usr/bin/env bash
cargo ndk --platform 21 --target x86_64-linux-android build --locked --release --features "flutter${HOSTCORE_CARGO_EXTRA_FEATURES:+,$HOSTCORE_CARGO_EXTRA_FEATURES}"
