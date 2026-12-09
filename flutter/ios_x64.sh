#!/usr/bin/env bash
cargo build --locked --features "flutter${RUSTDESK_CARGO_EXTRA_FEATURES:+,$RUSTDESK_CARGO_EXTRA_FEATURES}" --release --target x86_64-apple-ios --lib
