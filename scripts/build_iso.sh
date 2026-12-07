#!/bin/bash
# scripts/build_iso.sh - HorizOS のブート可能なISOイメージを作成

set -e

ARCH="${ARCH:-x86_64}"
echo "HorizOS ISO ビルドプロセスを開始 (ARCH: ${ARCH})。"

BUILD_DIR="build/iso"
ISO_DIR="${BUILD_DIR}/root"
mkdir -p "${ISO_DIR}/boot/grub"

CONFIG_FILE="build_config.ini"
if [ ! -f "${CONFIG_FILE}" ]; then
    echo "[エラー] ${CONFIG_FILE} が見つかりません。"
    exit 1
fi
# INIファイルの [kernel] セクションから version を抽出
KERNEL_VERSION=$(awk -F '=' '/^\[kernel\]/{f=1} f&&/^version/{print $2; exit}' "${CONFIG_FILE}" | tr -d ' "\r')
if [ -z "${KERNEL_VERSION}" ]; then
    echo "[エラー] ${CONFIG_FILE} からカーネルバージョンが読み取れませんでした。"
    exit 1
fi


# 1. 必要なバイナリの確認
if [ "$ARCH" = "x86_64" ]; then
    KERNEL_IMAGE="build/linux-${KERNEL_VERSION}/arch/x86/boot/bzImage"
    GRUB_PLATFORM="i386-pc"
elif [ "$ARCH" = "aarch64" ]; then
    KERNEL_IMAGE="build/linux-${KERNEL_VERSION}/arch/arm64/boot/Image"
    GRUB_PLATFORM="arm64-efi"
elif [ "$ARCH" = "riscv64" ]; then
    KERNEL_IMAGE="build/linux-${KERNEL_VERSION}/arch/riscv/boot/Image"
    GRUB_PLATFORM="riscv64-efi"
else
    echo "${ARCH} は ISO ビルド未対応のアーキテクチャです。ISOステップをスキップします。"
    exit 0
fi

if [ ! -f "$KERNEL_IMAGE" ]; then
    echo "[エラー] カーネルイメージが見つかりません: ${KERNEL_IMAGE}"
    exit 1
fi

if [ ! -f "horiz-rootfs.tar.gz" ]; then
    echo "[エラー] rootfs.tar.gz が見つかりません。"
    exit 1
fi

# 2. ISO 用 initramfs の作成
echo "ISO 用 initramfs を生成中..."
INITRAMFS_DIR="${BUILD_DIR}/initramfs"
mkdir -p "${INITRAMFS_DIR}"
tar xzf horiz-rootfs.tar.gz -C "${INITRAMFS_DIR}"

# initramfs を cpio 形式で固める
(cd "${INITRAMFS_DIR}" && find . | cpio -H newc -o | gzip > "../initrd.img")
cp "${BUILD_DIR}/initrd.img" "${ISO_DIR}/boot/initrd.img"
cp "$KERNEL_IMAGE" "${ISO_DIR}/boot/vmlinuz"

OS_VERSION=$(awk -F '=' '/^\[workspace\.package\]/{f=1} f&&/^version/{print $2; exit}' horiz-core/Cargo.toml | tr -d ' "\r')

# 3. GRUB 設定の作成
echo "GRUB 設定ファイルを生成中..."
cat <<EOF > "${ISO_DIR}/boot/grub/grub.cfg"
set default=0
set timeout=5

menuentry "HorizOS v${OS_VERSION} (${ARCH})" {
    linux /boot/vmlinuz quiet console=ttyS0 console=tty0
    initrd /boot/initrd.img
}
EOF

# 4. ISO イメージの生成
echo "xorriso を使用して ISO イメージを生成中..."
OUTPUT_ISO="horiz-${ARCH}.iso"

# GitHub Actions 環境（Ubuntu）では grub-mkrescue を使用
# --target オプションは xorriso に不正なオプションを渡すため使用しない
# x86_64: grub-pc-bin がインストール済みのため grub-mkrescue がデフォルトで i386-pc を使用
# aarch64: EFI 用モジュールディレクトリを明示指定
if [ "$ARCH" = "x86_64" ]; then
    grub-mkrescue -o "${OUTPUT_ISO}" "${ISO_DIR}" -- -as mkisofs -r
elif [ "$ARCH" = "aarch64" ]; then
    grub-mkrescue -d /usr/lib/grub/arm64-efi -o "${OUTPUT_ISO}" "${ISO_DIR}"
elif [ "$ARCH" = "riscv64" ]; then
    # Ubuntu の amd64 向けアーカイブには riscv64 用の GRUB モジュールが無いため、
    # Ubuntu ports (riscv64) から grub-efi-riscv64-bin を取得し、バージョンを
    # そろえた grub-common の grub-mkimage で EFI バイナリを生成する。
    # 取得するパッケージはバージョンと SHA-256 を固定して検証する。
    GRUB_RISCV_DEB="grub-efi-riscv64-bin_2.12-1ubuntu7_riscv64.deb"
    GRUB_RISCV_SHA256="8e7f6e1de34370ca9e38934c91f74d33b0819637ee9d1b534af291532a668293"
    GRUB_COMMON_DEB="grub-common_2.12-1ubuntu7_amd64.deb"
    GRUB_COMMON_SHA256="d8110b97b6fb6da40449c74b9cb527f02965dffaae8344399a711617f5a69249"
    GRUB_WORK="${BUILD_DIR}/grub-riscv64"
    mkdir -p "${GRUB_WORK}"
    curl -fsSL -o "${GRUB_WORK}/${GRUB_RISCV_DEB}" "https://ports.ubuntu.com/ubuntu-ports/pool/main/g/grub2/${GRUB_RISCV_DEB}"
    curl -fsSL -o "${GRUB_WORK}/${GRUB_COMMON_DEB}" "https://archive.ubuntu.com/ubuntu/pool/main/g/grub2/${GRUB_COMMON_DEB}"
    (cd "${GRUB_WORK}" && echo "${GRUB_RISCV_SHA256}  ${GRUB_RISCV_DEB}" | sha256sum -c - && echo "${GRUB_COMMON_SHA256}  ${GRUB_COMMON_DEB}" | sha256sum -c -)
    dpkg-deb -x "${GRUB_WORK}/${GRUB_RISCV_DEB}" "${GRUB_WORK}/modules"
    dpkg-deb -x "${GRUB_WORK}/${GRUB_COMMON_DEB}" "${GRUB_WORK}/tools"
    "${GRUB_WORK}/tools/usr/bin/grub-mkimage" \
        -d "${GRUB_WORK}/modules/usr/lib/grub/riscv64-efi" \
        -O riscv64-efi -o "${GRUB_WORK}/BOOTRISCV64.EFI" -p /boot/grub \
        part_gpt part_msdos fat iso9660 normal linux configfile echo test search search_fs_file
    # EFI システムパーティション (FAT) を作成し、El Torito の UEFI ブートイメージとして埋め込む
    ESP_IMG="${BUILD_DIR}/esp.img"
    dd if=/dev/zero of="${ESP_IMG}" bs=1M count=16
    mformat -i "${ESP_IMG}" ::
    mmd -i "${ESP_IMG}" ::/EFI ::/EFI/BOOT
    mcopy -i "${ESP_IMG}" "${GRUB_WORK}/BOOTRISCV64.EFI" ::/EFI/BOOT/BOOTRISCV64.EFI
    mcopy -i "${ESP_IMG}" "${ISO_DIR}/boot/grub/grub.cfg" ::/EFI/BOOT/grub.cfg
    cp "${ESP_IMG}" "${ISO_DIR}/boot/esp.img"
    xorriso -as mkisofs -r -o "${OUTPUT_ISO}" -eltorito-alt-boot -e boot/esp.img -no-emul-boot "${ISO_DIR}"
fi

echo "ISO ビルド完了: ${OUTPUT_ISO}"
