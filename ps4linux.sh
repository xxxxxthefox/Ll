#!/usr/bin/env bash
# تجهيز فلاشة psxitarch وإقلاعها على PS4 (لازم GoldHEN + PayLoader)
# التشغيل:  bash ps4linux.sh /dev/sdX
# فحص فقط:  bash ps4linux.sh --check /dev/sdX
set -euo pipefail

DIR="${DIR:-$HOME/ps4linux}"
PS4_IP="${PS4_IP:-192.168.8.16}"
LOADER="${LOADER:-linux-1024mb.elf}"
KERNEL="bzImage-belize-7.1.7"
MNT=/mnt/ps4usb
CHECK_ONLY=0
if [ "${1:-}" = --check ]; then CHECK_ONLY=1; shift; fi
DEV="${1:-}"

die()   { echo "خطأ: $*" >&2; exit 1; }
pause() { read -rp "$* ثم اضغط Enter... " _; }

# ---------- الفحص الكامل (ما يغير شيء) ----------
errors=()
bad() { errors+=("$*"); echo "✗ $*"; }
good() { echo "✓ $*"; }

for c in xz dd cmp lsblk findmnt blockdev partprobe udevadm sudo ping timeout find; do
  command -v "$c" >/dev/null || [ -x "/sbin/$c" ] || [ -x "/usr/sbin/$c" ] || bad "أمر ناقص: $c"
done

# يدور على الملف في DIR ثم المجلد الحالي ثم كل مجلد البيت
locate_file() {
  local p
  for p in "$DIR/$1" "$PWD/$1"; do
    if [ -s "$p" ]; then realpath "$p"; return; fi
  done
  find "$HOME" -type f -name "$1" -size +0 -print -quit 2>/dev/null || true
}

declare -A F
for n in psxitarch-usb.img.xz.part1 psxitarch-usb.img.xz.part2 "$KERNEL" initramfs.cpio.gz "$LOADER"; do
  F[$n]=$(locate_file "$n")
  if [ -n "${F[$n]}" ]; then good "$n: ${F[$n]}"; else bad "ملف ناقص: $n"; fi
done
PART1=${F[psxitarch-usb.img.xz.part1]}
PART2=${F[psxitarch-usb.img.xz.part2]}

if [ -n "$PART1" ] && [ -n "$PART2" ]; then
  echo "أفحص سلامة الصورة (ياخذ كم دقيقة)..."
  if cat "$PART1" "$PART2" | xz -t; then good "الصورة سليمة"; else bad "الصورة تالفة أو ناقصة، نزلها من جديد"; fi
fi

# إذا ما حددت الفلاشة، يختارها فقط لو فيه USB واحدة
if [ -z "$DEV" ]; then
  mapfile -t usb < <(lsblk -dnpo NAME,TRAN | awk '$2=="usb"{print $1}')
  if [ "${#usb[@]}" -eq 1 ]; then DEV=${usb[0]}; fi
fi
if [[ "$DEV" =~ ^/dev/sd[a-z]$ ]] && [ "$(lsblk -dno TRAN "$DEV" 2>/dev/null)" = usb ]; then
  if [ "$(lsblk -bdno SIZE "$DEV")" -ge 14000000000 ]; then good "الفلاشة: $DEV"; else bad "الفلاشة أصغر من 16GB"; fi
else
  lsblk -d -o NAME,SIZE,TRAN,MODEL
  bad "ما تحددت فلاشة USB، مثال: bash ps4linux.sh /dev/sdb"
fi

if ping -c 2 -W 2 "$PS4_IP" >/dev/null 2>&1; then good "PS4 يرد على $PS4_IP"
else echo "! PS4 ما يرد على $PS4_IP (عادي إذا كان طافي، تأكد من IP قبل الإرسال)"; fi

if [ "${#errors[@]}" -gt 0 ]; then
  echo; echo "فيه ${#errors[@]} مشاكل، صلحها وشغل من جديد:"
  printf ' - %s\n' "${errors[@]}"
  exit 1
fi
echo "كل الفحوصات تمام"
if [ "$CHECK_ONLY" = 1 ]; then exit 0; fi
sudo -v || die "كلمة المرور غلط"

KERNEL_PATH=${F[$KERNEL]}
INITRD_PATH=${F[initramfs.cpio.gz]}
LOADER_PATH=${F[$LOADER]}
mkdir -p "$DIR"
cd "$DIR"

unmount_all() {
  for p in "$DEV"?*; do
    if findmnt -rn -S "$p" >/dev/null; then sudo umount "$p"; fi
  done
}

# ---------- 1) الحرق ----------
lsblk -o NAME,SIZE,TRAN,MODEL,LABEL "$DEV"
read -rp "راح ينمسح كل شي في $DEV. اكتب YES للمتابعة: " ok
[ "$ok" = YES ] || die "تم الإلغاء"
unmount_all
echo "جاري الحرق (تقريباً 17 دقيقة)..."
cat "$PART1" "$PART2" | xz -dc |
  sudo dd of="$DEV" bs=4M iflag=fullblock conv=fsync status=progress

# ---------- 2) التحقق من الكتابة ----------
echo "جاري فحص الفلاشة..."
sync
unmount_all
sudo blockdev --flushbufs "$DEV"
echo 3 | sudo tee /proc/sys/vm/drop_caches >/dev/null
set +e
cat "$PART1" "$PART2" | xz -dc |
  sudo cmp -l - "$DEV" 2>cmp.err | wc -l > cmp.count
st=("${PIPESTATUS[@]}")
set -e
[ "${st[1]}" -eq 0 ] && [ "${st[2]}" -le 1 ] || { cat cmp.err; die "فشلت قراءة الفلاشة أو الصورة"; }
diff_count=$(cat cmp.count)
echo "عدد البايتات المختلفة: $diff_count"
[ "$diff_count" -lt 1000 ] || die "الفلاشة غالباً تالفة، استخدم غيرها"

# ---------- 3) ملفات الإقلاع ----------
sudo partprobe "$DEV" 2>/dev/null || true
sudo udevadm settle
[ -b "${DEV}1" ] && [ -b "${DEV}2" ] || die "الأقسام ما ظهرت، افصل الفلاشة أو غيرها"
unmount_all
sudo mkdir -p "$MNT"
sudo mount "${DEV}1" "$MNT"
sudo cp "$KERNEL_PATH" "$MNT/bzImage"
sudo cp "$INITRD_PATH" "$MNT/initramfs.cpio.gz"
echo 'root=LABEL=psxitarch rootfstype=ext4 rootwait rw console=tty0 panic=0 loglevel=7' |
  sudo tee "$MNT/bootargs.txt" >/dev/null
sync
ls -l "$MNT"
sudo umount "$MNT"
echo "الفلاشة جاهزة"

# ---------- 4) الإقلاع على PS4 ----------
pause "افصل الفلاشة. شغّل PS4 وفعّل GoldHEN و PayLoader و KLog"
timeout 600 bash -c "cat < /dev/tcp/$PS4_IP/3232" > klog.txt 2>&1 &
KPID=$!
trap 'kill $KPID 2>/dev/null || true' EXIT
pause "ركّب الفلاشة في PS4 وانتظر 10 ثواني"
cat "$LOADER_PATH" > "/dev/tcp/$PS4_IP/9090" || die "ما قدرت أرسل اللودر، تأكد من IP و PayLoader"
echo "SENT"
echo "إذا طلب منك على الشاشة: من يد التحكم اختر (إيقاف تشغيل PS4) مو السكون، ولا تفصل الفلاشة."
pause "انتظر دقيقتين"
grep -a "sys_kexec" klog.txt || echo "ما ظهر sys_kexec، شوف $DIR/klog.txt"
