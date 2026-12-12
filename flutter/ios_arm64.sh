#!/usr/bin/env bash
cargo build --locked --features "flutter,hwcodec${HOSTCORE_CARGO_EXTRA_FEATURES:+,$HOSTCORE_CARGO_EXTRA_FEATURES}" --release --target aarch64-apple-ios --lib
