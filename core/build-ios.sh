#!/bin/sh
# 编译 Rust 内核并生成 Swift 接口。xcodegen generate 之前先跑一次；改了 core/ 之后再跑。
#   core/build-ios.sh        真机
#   core/build-ios.sh sim    真机 + 模拟器（Apple 芯片的 Mac）
set -eu
cd "$(dirname "$0")"
export IPHONEOS_DEPLOYMENT_TARGET=17.0

targets=aarch64-apple-ios
if [ "${1:-}" = sim ]; then targets="$targets aarch64-apple-ios-sim"; fi
for target in $targets; do
    rustup target add "$target"
    cargo build --release --locked --lib --target "$target"
done

rm -rf generated
cargo run --locked --features bindgen --bin uniffi-bindgen -- \
    generate --language swift --no-format --out-dir generated \
    target/aarch64-apple-ios/release/liblinterm_core.a
mv generated/linterm_coreFFI.modulemap generated/module.modulemap
