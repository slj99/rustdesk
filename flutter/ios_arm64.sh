#!/usr/bin/env bash
cargo build --locked --features "flutter,hwcodec${RUSTDESK_CARGO_EXTRA_FEATURES:+,$RUSTDESK_CARGO_EXTRA_FEATURES}" --release --target aarch64-apple-ios --lib
