#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
root=$PWD
partition=${PARTITION_NAME:-system}
image_url=${IMAGE_URL:?IMAGE_URL must be a direct URL to a full OTA ZIP}

if [[ ! $partition =~ ^[a-zA-Z0-9_]+$ ]]; then
    echo "Invalid partition name: use only letters, digits, and underscores." >&2
    exit 1
fi
if [[ ! $image_url =~ ^https?:// ]]; then
    echo "IMAGE_URL must be an HTTP(S) URL." >&2
    exit 1
fi
if [[ -e work ]]; then
    echo "work/ already exists; remove or move it before running this script." >&2
    exit 1
fi

work=$root/work
mount_dir=$work/mount
output=$root/out/${partition}_modified.img.xz
mounted=false
cleanup() {
    local status=$?
    trap - EXIT
    if $mounted; then
        if ! sudo umount "$mount_dir"; then
            echo "Could not unmount $mount_dir; leaving work/ intact for manual cleanup." >&2
            exit 1
        fi
    fi
    sudo rm -rf -- "$work"
    if (( status != 0 )); then
        rm -f -- "$output.part"
    fi
    exit "$status"
}
trap cleanup EXIT
mkdir -p "$work" "$root/out" "$mount_dir"
rm -f -- "$output" "$output.part"

echo "Downloading OTA ZIP..."
curl --fail --location --retry 3 --proto '=http,https' --proto-redir '=http,https' \
    --output "$work/rom.zip" "$image_url"
unzip -p "$work/rom.zip" payload.bin > "$work/payload.bin"
rm -f "$work/rom.zip"

echo "Downloading latest payload-dumper-go..."
curl --fail --location --retry 3 --proto '=https' --proto-redir '=https' \
    https://api.github.com/repos/ssut/payload-dumper-go/releases/latest \
    --output "$work/release.json"
mapfile -t asset < <(python3 - "$work/release.json" <<'PY'
import json, re, sys
with open(sys.argv[1], encoding="utf-8") as f:
    release = json.load(f)
assets = [a for a in release["assets"]
          if re.fullmatch(r"payload-dumper-go_.+_linux_amd64\.tar\.gz", a["name"])]
if len(assets) != 1 or not re.fullmatch(r"sha256:[0-9a-f]{64}", assets[0].get("digest") or ""):
    sys.exit("Cannot identify a Linux amd64 release asset with a SHA-256 digest")
url = assets[0]["browser_download_url"]
if not url.startswith("https://github.com/ssut/payload-dumper-go/releases/download/"):
    sys.exit("Unexpected payload-dumper-go download URL")
print(url)
print(assets[0]["digest"][7:])
PY
)
if (( ${#asset[@]} != 2 )); then
    echo "Failed to select a verified payload-dumper-go release." >&2
    exit 1
fi
curl --fail --location --retry 3 --proto '=https' --proto-redir '=https' \
    --output "$work/dumper.tar.gz" "${asset[0]}"
echo "${asset[1]}  $work/dumper.tar.gz" | sha256sum --check --status
tar -xzf "$work/dumper.tar.gz" -C "$work" payload-dumper-go
rm -f "$work/dumper.tar.gz" "$work/release.json"
chmod +x "$work/payload-dumper-go"
"$work/payload-dumper-go" -p "$partition" -o "$work/images" "$work/payload.bin"
rm -f "$work/payload.bin" "$work/payload-dumper-go"
image=$work/images/$partition.img
if [[ ! -f $image ]]; then
    echo "The payload does not contain $partition.img." >&2
    exit 1
fi
find "$work/images" -maxdepth 1 -type f -name '*.img' ! -name "$partition.img" -delete

fs_type=$(blkid -p -s TYPE -o value "$image" || true)
case $fs_type in
    ext4)
        sudo mount -o loop,rw "$image" "$mount_dir"
        mounted=true
        tree=$mount_dir
        ;;
    erofs)
        sudo mount -o loop,ro "$image" "$mount_dir"
        mounted=true
        mkdir "$work/tree"
        sudo cp -a "$mount_dir/." "$work/tree/"
        sudo umount "$mount_dir"
        mounted=false
        rm -f "$image"
        tree=$work/tree
        ;;
    *)
        echo "Unsupported filesystem '${fs_type:-unknown}' in $partition.img; expected ext4 or erofs." >&2
        exit 1
        ;;
esac

if [[ $partition == system ]]; then
    system_tree=$tree
    if [[ -d $tree/system && ! -L $tree/system ]]; then
        system_tree=$tree/system
    fi
    # Change display properties only; keep compatibility properties and attribution intact.
    prop=$system_tree/build.prop
    if [[ -f $prop && ! -L $prop ]]; then
        sudo python3 - "$prop" <<'PY'
import sys
path = sys.argv[1]
with open(path, "r+", encoding="utf-8") as f:
    lines = f.readlines()
    f.seek(0)
    for line in lines:
        key = line.partition("=")[0]
        if key in ("ro.build.display.id", "ro.lineage.display.version"):
            line = key + "=QuiltOS\n"
        f.write(line)
    f.truncate()
PY
    fi
    mkdir -p "$work/animation/part0"
    printf '1080 1920 30\np 0 0 part0\n' > "$work/animation/desc.txt"
    convert -size 1080x1920 xc:black -fill white -font DejaVu-Sans \
        -gravity center -pointsize 150 -annotate +0+0 QuiltOS "$work/animation/part0/00000.png"
    (cd "$work/animation" && zip -0 -q "$work/bootanimation.zip" desc.txt part0/00000.png)
    if [[ -L $system_tree/media || -L $system_tree/media/bootanimation.zip ]]; then
        echo "Refusing to follow a symlink for the boot animation." >&2
        exit 1
    fi
    sudo mkdir -p "$system_tree/media"
    if [[ -f $system_tree/media/bootanimation.zip && ! -L $system_tree/media/bootanimation.zip ]]; then
        sudo sh -c 'cat "$1" > "$2"' sh "$work/bootanimation.zip" "$system_tree/media/bootanimation.zip"
    else
        sudo install -m 0644 "$work/bootanimation.zip" "$system_tree/media/bootanimation.zip"
    fi
    rm -rf "$work/animation" "$work/bootanimation.zip"
fi

# Remove known bundled Google apps from the selected partition only.
for app in Phonesky PrebuiltGmsCore GoogleServicesFramework GoogleFeedback \
           GoogleOneTimeInitializer GooglePartnerSetup Velvet Chrome Gmail2 \
           Maps YouTube Drive Photos; do
    for base in "$tree" "$tree/system"; do
        if [[ -L $base ]]; then
            continue
        fi
        for dir in app priv-app; do
            if [[ -d $base/$dir && ! -L $base/$dir ]]; then
                sudo rm -rf -- "$base/$dir/$app"
            fi
        done
    done
done

overlay=$root/overlay/$partition
if [[ -d $overlay ]]; then
    tar -C "$overlay" --exclude=.gitkeep -cf - . | sudo tar -C "$tree" --no-same-owner -xf -
fi

if [[ $fs_type == ext4 ]]; then
    sudo umount "$mount_dir"
    mounted=false
else
    sudo mkfs.erofs -zlz4hc "$image" "$tree"
    sudo rm -rf "$tree"
fi
echo "Compressing modified image..."
sudo cat "$image" | xz -T0 > "$output.part"
mv "$output.part" "$output"
echo "Created $output"
