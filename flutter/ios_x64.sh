#!/usr/bin/env bash
cargo build --locked --features "flutter${HOSTCORE_CARGO_EXTRA_FEATURES:+,$HOSTCORE_CARGO_EXTRA_FEATURES}" --release --target x86_64-apple-ios --lib
