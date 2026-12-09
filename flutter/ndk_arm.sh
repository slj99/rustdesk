#!/usr/bin/env bash
cargo ndk --platform 21 --target armv7-linux-androideabi build --locked --release --features "flutter,hwcodec${RUSTDESK_CARGO_EXTRA_FEATURES:+,$RUSTDESK_CARGO_EXTRA_FEATURES}"
