# QuiltOS partition repacker

Customize a **full** LineageOS OTA ZIP containing `payload.bin` without building
Android. The manual GitHub Actions workflow extracts and modifies one partition
at a time; it does not produce a complete installable ROM or an OTA update.
Incremental OTAs, legacy ZIPs without `payload.bin`, and filesystems other than
ext4 and EROFS are not supported.

## What is customized

For `system`, the script sets existing display-version properties to `QuiltOS`
and installs a simple QuiltOS text boot animation at `system/media/bootanimation.zip`
(or `media/bootanimation.zip` when the image is already system-rooted). An
overlay can replace this animation. Devices that use a different animation
location or a product-specific animation may require a device-specific overlay.

On the selected partition, it removes these exact app-directory names from
`app/` and `priv-app/`: `Phonesky`, `PrebuiltGmsCore`,
`GoogleServicesFramework`, `GoogleFeedback`, `GoogleOneTimeInitializer`,
`GooglePartnerSetup`, `Velvet`, `Chrome`, `Gmail2`, `Maps`, `YouTube`, `Drive`,
and `Photos`. Stock LineageOS normally does not include Google apps. Names,
locations, and dependencies differ across devices and releases; apps in other
partitions or `/data` are not removed. Process each relevant partition separately
and inspect the result. Removing services may break apps or setup.

This is best-effort customization, **not** a complete rebrand or de-Googling:
compiled resources, Settings, package names, compatibility properties, vendor
components, and other partitions can still refer to LineageOS or Google.
Replacing all of them requires device- and release-specific changes, often a
source build. Upstream attribution and licenses remain applicable.

## Overlay

Put files under `overlay/<partition>/` using paths relative to that partition's
root. For example:

```text
overlay/
  system/
    system/media/bootanimation.zip
    system/app/MyApp/MyApp.apk
  product/
    etc/my-config.conf
```

Some system images have `app/`, `media/`, and `build.prop` directly at the
partition root rather than under `system/`; inspect the actual image first.
The overlay is applied **after** the built-in changes and can replace files
such as `build.prop` or `bootanimation.zip`. `.gitkeep` files are not copied.
Store APKs, boot animations, and configuration files in their Android paths.
Files are copied as root with the permissions recorded in the checkout. Verify
ownership, modes, SELinux labels, and app permissions for your device: Git does
not preserve Android ownership or SELinux labels, and new overlay files are not
automatically labeled. Do not put secrets in the repository or overlay.

## Run the workflow

1. Commit your overlay to your fork, then open **Actions → Repack QuiltOS
   partition → Run workflow** on the desired branch.
2. Provide `image_url`, a direct HTTP(S) download link to a full, device-matched
   LineageOS ZIP. Set `partition_name` to e.g. `system` (default) or `product`.
   Only use trusted images and overlays: the runner mounts the supplied image
   and processes its contents with elevated privileges.
3. When the run finishes, download the `quiltos-<partition>` artifact. It
   contains `<partition>_modified.img.xz`. The ZIP, payload, and temporary images
   are deleted as soon as possible. Large images may still exceed runner disk
   space, especially while extracting and rebuilding EROFS; ext4 images must
   already have enough free filesystem space for the overlay.

Locally on Ubuntu with the workflow dependencies installed, run
`IMAGE_URL='https://example.com/full-ota.zip' PARTITION_NAME=system ./scripts/build.sh`.
The script requires passwordless `sudo` for mounting and image manipulation,
and refuses to overwrite an existing `work/` directory.

## Flashing and recovery

**Flashing can brick or wipe a device.** Use only the exact device and build,
unlock its bootloader first, back up data and stock images, and have a tested
recovery path. Unlocking commonly wipes data and can reduce security. The output
is a raw partition image, not a flashable OTA ZIP. Ensure the image fits the
partition and that its filesystem and SELinux metadata are valid for the device.
EROFS rebuilding may change filesystem features and metadata; host tools may not
preserve all Android extended attributes or SELinux labels. Validate on your
device before relying on it.

Changes invalidate Android Verified Boot (AVB) signatures and dm-verity.
Use a device-specific signing/AVB procedure, or, **only if your device supports
it**, disable verification using the matching stock `vbmeta.img`. For example:

```sh
xz -dk system_modified.img.xz
# Device-specific: use the correct vbmeta and flashing mode for your device.
fastboot --disable-verity --disable-verification flash vbmeta vbmeta.img
fastboot reboot fastboot
fastboot flash system system_modified.img
fastboot reboot
```

Dynamic partitions generally require userspace **fastbootd** (`fastboot reboot
fastboot`); partition names, A/B slots, chained `vbmeta` partitions, and flashing
commands vary. Follow the device's instructions rather than assuming this
example applies. Disabling verification weakens security and can still fail
on some devices. Never relock the bootloader with modified, unsigned images.
