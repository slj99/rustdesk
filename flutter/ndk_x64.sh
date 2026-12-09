#!/usr/bin/env bash
cargo ndk --platform 21 --target x86_64-linux-android build --locked --release --features "flutter${RUSTDESK_CARGO_EXTRA_FEATURES:+,$RUSTDESK_CARGO_EXTRA_FEATURES}"
