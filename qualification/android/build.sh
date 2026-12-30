set -eu
ndk=${ANDROID_NDK_HOME:?}
export PATH="$ndk/toolchains/llvm/prebuilt/linux-x86_64/bin:$PATH"
export CARGO_PROFILE_DEV_DEBUG=0 CARGO_INCREMENTAL=0
for target in "$@";do
case $target in
 aarch64-linux-android) abi=arm64-v8a;;
 x86_64-linux-android) abi=x86_64;;
 *) exit 2;;
esac
key=${target//-/_}
export CC_$key=$target'24-clang' CXX_$key=$target'24-clang++' AR_$key=llvm-ar
export CARGO_TARGET_${key^^}_LINKER=$target'24-clang'
export CARGO_TARGET_${key^^}_RUSTFLAGS='-C link-arg=-Wl,-z,max-page-size=16384'
cargo tree --locked --target "$target" -e features > "$abi.features"
if grep -q automatic-room-key-forwarding "$abi.features";then exit 5;fi
cargo build -j4 --locked --target "$target"
mkdir -p "jniLibs/$abi"
llvm-strip --strip-debug "target/$target/debug/libtrace_sandbox.so" -o "jniLibs/$abi/libtrace_sandbox.so"
done
