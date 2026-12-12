#!/bin/bash
# Called before Xcode signs Filemate. Build LGPL dependencies as replaceable
# dynamic libraries. Never rely on the end user's Homebrew installation.
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
base="$PROJECT_DIR/usb"
out="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
licenses="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/USB"
cache="$PROJECT_DIR/Flutter/ephemeral/usb"
mkdir -p "$out" "$cache" "$licenses"
cd "$cache"

fetch() {
  local url="$1" hash="$2" archive="${1##*/}"
  if [[ ! -f "$archive" ]]; then
    curl --fail --location --silent --show-error --retry 3 "$url" -o "$archive.part"
    mv "$archive.part" "$archive"
  fi
  echo "$hash  $archive" | shasum -a 256 -c -
}

fetch https://github.com/libusb/libusb/releases/download/v1.0.29/libusb-1.0.29.tar.bz2 \
  5977fc950f8d1395ccea9bd48c06b3f808fd3c2c961b44b0c2e6e29fc3a70a85
fetch https://github.com/libmtp/libmtp/releases/download/v1.1.22/libmtp-1.1.22.tar.gz \
  c3fcf411aea9cb9643590cbc9df99fa5fe30adcac695024442973d76fa5f87bc

# Both Darwin targets are little endian LP64. Generate feature headers once
# and use clang's multi-architecture driver for the selected Xcode slices.
flags=(-O2 -dynamiclib -mmacosx-version-min="$MACOSX_DEPLOYMENT_TARGET")
for arch in $ARCHS; do flags+=(-arch "$arch"); done
usb="$cache/libusb-1.0.29"
mtp="$cache/libmtp-1.1.22"
key=$(shasum -a 256 "$base/build.sh" | cut -c1-12)
products="$cache/$key-$MACOSX_DEPLOYMENT_TARGET-${ARCHS// /-}"
mkdir -p "$products"
if [[ ! -e "$products/ready" ]]; then
  tar xf libusb-1.0.29.tar.bz2
  tar xf libmtp-1.1.22.tar.gz
  (
    cd "$usb"
    ./configure --disable-dependency-tracking --disable-static
    clang "${flags[@]}" -I. -Ilibusb -Ilibusb/os \
      libusb/{core,descriptor,hotplug,io,strerror,sync}.c \
      libusb/os/{darwin_usb,events_posix,threads_posix}.c \
      -lobjc -framework IOKit -framework CoreFoundation -framework Security \
      -install_name @loader_path/libusb-1.0.0.dylib -o "$products/libusb-1.0.0.dylib"
  )
  (
    cd "$mtp"
    LIBUSB_CFLAGS="-I$usb/libusb" LIBUSB_LIBS="$products/libusb-1.0.0.dylib" \
      LIBS=-liconv ./configure --disable-dependency-tracking --disable-static --disable-mtpz --disable-doxygen
    clang "${flags[@]}" -I. -Isrc -I"$usb/libusb" -DHAVE_CONFIG_H -DUSE_DARWIN \
      src/{libmtp,unicode,util,playlist-spl,ptp,libusb1-glue}.c \
      "$products/libusb-1.0.0.dylib" -liconv -framework IOKit \
      -install_name @loader_path/libmtp.9.dylib -o "$products/libmtp.9.dylib"
  )
  touch "$products/ready"
fi
clang "${flags[@]}" -I"$usb/libusb" -I"$mtp/src" "$base/bridge.c" \
  "$products/libmtp.9.dylib" "$products/libusb-1.0.0.dylib" \
  -install_name @loader_path/libfilemate_usb.dylib -o "$products/libfilemate_usb.dylib"

for lib in libusb-1.0.0.dylib libmtp.9.dylib libfilemate_usb.dylib; do
  cp -f "$products/$lib" "$out/$lib"
  codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" --timestamp=none "$out/$lib"
done
cp "$usb/COPYING" "$licenses/libusb-1.0.29.txt"
cp "$mtp/COPYING" "$licenses/libmtp-1.1.22.txt"
