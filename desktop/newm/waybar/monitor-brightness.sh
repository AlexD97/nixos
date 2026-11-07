# External-monitor brightness without Eww, cached values or fixed display IDs.
# writeShellApplication supplies Bash, strict mode and the required commands.

fail() {
    notify-send "Bildschirmhelligkeit" "$1"
    exit 1
}

if ! detection=$(ddcutil detect --brief 2>/dev/null); then
    fail "Keine steuerbaren Monitore gefunden. DDC/CI und I²C-Zugriff prüfen."
fi

mapfile -t monitors < <(awk '
    /^Display [0-9]+/ { valid = 1; bus = "" }
    /^Invalid display/ { valid = 0 }
    valid && /I2C bus:/ { bus = $NF }
    valid && /Monitor:/ && bus != "" {
        sub(/^[[:space:]]*Monitor:[[:space:]]*/, "")
        split($0, fields, ":")
        print bus "\t" (fields[2] != "" ? fields[2] : $0)
    }
' <<< "$detection")

((${#monitors[@]})) || fail "Keine DDC/CI-Monitore gefunden."

labels=()
for monitor in "${monitors[@]}"; do
    labels+=("${monitor#*$'\t'}")
done

if ! selected=$(printf '%s\n' "${labels[@]}" | rofi -dmenu -i -no-custom \
    -format i -p "Bildschirm"); then
    exit 0
fi
[[ "$selected" =~ ^[0-9]+$ ]] || exit 0
((selected < ${#monitors[@]})) || exit 0
bus=${monitors[selected]%%$'\t'*}
bus=${bus##*/i2c-}

if ! reading=$(ddcutil --bus "$bus" getvcp 10 --brief 2>/dev/null); then
    fail "Die Helligkeit von ${labels[selected]} lässt sich nicht lesen."
fi
read -r current maximum < <(awk '$1 == "VCP" && $2 == "10" && $3 == "C" { print $4, $5 }' <<< "$reading") \
    || fail "Der Monitor meldet keine Helligkeit."
[[ "$current" =~ ^[0-9]+$ && "$maximum" =~ ^[0-9]+$ ]] \
    || fail "Ungültige Helligkeitsantwort des Monitors."
((maximum > 0)) || fail "Der Monitor meldet keinen Helligkeitsbereich."
percent=$((current * 100 / maximum))

if ! value=$(printf '%s\n' '5%' '10%' '20%' '30%' '40%' '50%' '60%' '70%' '80%' '90%' '100%' \
    | rofi -dmenu -i -p "Helligkeit" \
        -mesg "${labels[selected]} · aktuell ${percent}% · eigenen Wert 0–100 eingeben"); then
    exit 0
fi
[[ "$value" =~ ^([0-9]{1,3})%?$ ]] || fail "Bitte einen Wert von 0 bis 100 eingeben."
value=$((10#${BASH_REMATCH[1]}))
((value <= 100)) || fail "Bitte einen Wert von 0 bis 100 eingeben."
target=$(((value * maximum + 50) / 100))

if ! ddcutil --bus "$bus" setvcp 10 "$target"; then
    fail "Die Helligkeit von ${labels[selected]} konnte nicht gesetzt werden."
fi
