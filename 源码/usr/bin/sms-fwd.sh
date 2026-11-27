#!/bin/sh
# SY108 短信转发：读 modem 短信 -> 企业微信机器人
# 长短信（UDH 拼接）先按 ref 把各段拼齐，再作为一条推送，不再拆成两条
DEV=$(uci -q get smsfwd.main.dev || echo /dev/wwan0at0)
HOOK=$(uci -q get smsfwd.main.hook)
KEEP=$(uci -q get smsfwd.main.keep)
[ -z "$KEEP" ] && KEEP=40
WAIT=$(uci -q get smsfwd.main.waitpolls)
[ -z "$WAIT" ] && WAIT=30
SEEN=/etc/smsfwd.seen
TMP=/tmp/sms-fwd.$$
PEND=/tmp/sms-fwd.pend
LOCK=/var/run/sms-fwd.lock
MERGE=/usr/bin/sms-merge.awk

[ "$(uci -q get smsfwd.main.enabled)" = "0" ] && exit 0

collect() {
    /usr/bin/sms-at "$DEV" list > "$TMP.txt" 2>/dev/null
    /usr/bin/sms-at "$DEV" raw 'AT+CMGL=4' 2>/dev/null | tr -d '\r' |
        awk '/^\+CMGL:/ { gsub(/,/, " "); idx = $2; next }
             /^[0-9A-Fa-f]+$/ && length($0) >= 30 { print idx " " $0 }' > "$TMP.pdu"
    awk -v pf="$TMP.pdu" -f "$MERGE" "$TMP.pdu" "$TMP.txt" > "$TMP.msg" 2>/dev/null
}

push() {
    # $1 发件人  $2 时间  $3 正文
    [ -z "$HOOK" ] && return 1
    esc_s=$(printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')
    esc_t=$(printf '%s' "$3" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/[[:cntrl:]]/ /g')
    body=$(printf '{"msgtype":"text","text":{"content":"【短信】%s\\n时间：%s\\n内容：%s"}}' "$esc_s" "$2" "$esc_t")
    resp=$(/usr/bin/curl -s --max-time 12 -H 'Content-Type: application/json' -d "$body" "$HOOK" 2>/dev/null)
    case "$resp" in
        *'"errcode":0'*) return 0 ;;
        *) return 1 ;;
    esac
}

markseen() {
    echo "$1" >> "$SEEN"
}

pending_count() {
    # $1 sig；输出当前轮次，同时把计数加一写回
    pc=$(grep -F "$1" "$PEND" 2>/dev/null | cut -d' ' -f1 | head -n1)
    [ -z "$pc" ] && pc=0
    pc=$((pc + 1))
    grep -F -v "$1" "$PEND" > "$PEND.tmp" 2>/dev/null
    echo "$pc $1" >> "$PEND.tmp"
    mv "$PEND.tmp" "$PEND"
    echo "$pc"
}

pending_clear() {
    grep -F -v "$1" "$PEND" > "$PEND.tmp" 2>/dev/null
    mv "$PEND.tmp" "$PEND"
}

mkdir -p /var/run

if [ "$1" = "seed" ]; then
    touch "$SEEN"
    n=0
    # 刚开机时 AT 口可能还没就绪，先等，避免把 modem 里的旧短信当成新短信推一遍
    while [ "$n" -lt 30 ]; do
        if [ -c "$DEV" ]; then
            /usr/bin/sms-at "$DEV" list > "$TMP.txt" 2>/dev/null
            [ -s "$TMP.txt" ] && break
        fi
        n=$((n + 1))
        sleep 2
    done
    [ -s "$TMP.txt" ] || exit 0
    collect
    if [ -s "$TMP.msg" ]; then
        awk -F'\t' '{ print $1 "|" $2 "|" $7 }' "$TMP.msg" | while IFS='|' read -r sndr sct text; do
            printf '%s|%s|%s' "$sndr" "$sct" "$text" | md5sum | cut -d' ' -f1
        done >> "$SEEN"
        sort -u "$SEEN" -o "$SEEN"
        logger -t sms-fwd "seed: $(wc -l < "$SEEN" | tr -d ' ') msgs marked as seen"
    fi
    rm -f "$TMP.txt" "$TMP.pdu" "$TMP.msg"
    exit 0
fi

mkdir "$LOCK" 2>/dev/null || exit 0
trap 'rm -rf "$LOCK"; rm -f "$TMP.txt" "$TMP.pdu" "$TMP.msg" "$SEEN.tmp" "$PEND.tmp"' EXIT

[ -c "$DEV" ] || exit 0
collect
[ -s "$TMP.msg" ] || exit 0

touch "$SEEN"
DEL=""
while IFS='	' read -r sndr sct ref cnt tot idxs text; do
    [ -z "$text" ] && continue
    key=$(printf '%s|%s|%s' "$sndr" "$sct" "$text" | md5sum | cut -d' ' -f1)

    if [ "$DRYRUN" = "1" ]; then
        echo "GROUP ref=$ref from=$sndr at=$sct parts=$cnt/$tot idx=$idxs"
        echo "  $text"
        continue
    fi

    if [ "$cnt" -lt "$tot" ]; then
        # 长短信还没收齐：先等，别发半截；等够 WAIT 轮（默认 30 × 10 秒 ≈ 5 分钟）就发已收到的部分
        if grep -q "^$key$" "$SEEN" 2>/dev/null; then
            continue
        fi
        sig="$sndr|$ref|$tot"
        pc=$(pending_count "$sig")
        if [ "$pc" -lt "$WAIT" ]; then
            logger -t sms-fwd "long sms waiting $cnt/$tot ref=$ref from=$sndr"
            continue
        fi
        logger -t sms-fwd "long sms still $cnt/$tot ref=$ref from=$sndr, forwarding partial"
        push "$sndr" "$sct" "$text（长短信仅收到 $cnt/$tot 段）" && markseen "$key"
        continue
    fi

    pending_clear "$sndr|$ref|$tot"

    # 已经推过的直接从 modem 里删掉，不重复推送
    if grep -q "^$key$" "$SEEN" 2>/dev/null; then
        DEL="$DEL $(echo "${idxs%,}" | tr ',' ' ')"
        continue
    fi

    if push "$sndr" "$sct" "$text"; then
        markseen "$key"
        DEL="$DEL $(echo "${idxs%,}" | tr ',' ' ')"
        logger -t sms-fwd "forwarded from=$sndr at=$sct parts=$cnt/$tot"
    else
        logger -t sms-fwd "push failed from=$sndr parts=$cnt/$tot"
    fi
done < "$TMP.msg"

# 已处理掉的短信从 modem 存储里删掉（按序号降序删，避免删完序号错位）
if [ -n "$DEL" ]; then
    for i in $(echo $DEL | tr ' ' '\n' | sort -nr); do
        [ -n "$i" ] && /usr/bin/sms-at "$DEV" del "$i" >/dev/null 2>&1
    done
fi

tail -n "$KEEP" "$SEEN" > "$SEEN.tmp" 2>/dev/null && mv "$SEEN.tmp" "$SEEN"
