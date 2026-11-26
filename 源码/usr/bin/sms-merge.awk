# 把 modem 短信按 UDH 拼接信息合并：长短信（多段）拼成一条
# 用法：awk -v pf=/tmp/sms.pdu -f /usr/bin/sms-merge.awk /tmp/sms.pdu /tmp/sms.txt
#   pf  ：预处理后的 "序号 PDU十六进制" 每行一条
#   txt ：sms-at list 的原始输出（序号<TAB>发件人<TAB>时间<TAB>正文）
# 输出：发件人<TAB>时间<TAB>ref<TAB>已收到段数<TAB>总段数<TAB>序号列表<TAB>合并后正文

function udh(h,   i, n, ref, tot, seq) {
    n = length(h) - 12
    for (i = 1; i <= n; i++) {
        if (substr(h, i, 6) == "050003") {
            ref = substr(h, i + 6, 2)
            tot = substr(h, i + 8, 2) + 0
            seq = substr(h, i + 10, 2) + 0
            if (tot > 1 && seq >= 1 && seq <= tot) return ref " " tot " " seq
        }
    }
    return ""
}

BEGIN { FS = "\t" }

FILENAME == pf {
    sub(/\r$/, "", $0)
    split($0, a, " ")
    meta[a[1]] = udh(toupper(a[2]))
    next
}

{
    sub(/\r$/, "", $0)
    idx = $1 + 0
    sndr = $2
    sub(/^\+/, "", sndr)
    sct = $3
    text = $4
    m = meta[idx]
    if (m != "" && text != "") {
        split(m, mm, " ")
        ref = mm[1]
        tot = mm[2] + 0
        seq = mm[3] + 0
        # smsgw 没有跳过 UDH：6 字节 UDH 被当成 3 个 UCS2 字符塞在正文最前面（首字符固定是 U+0500）
        if (substr(text, 1, 2) == "\324\200") text = substr(text, 7)
        # 同一长短信各段 ref 相同，但时间戳可能差几秒，所以只按 发件人+ref 归组
        g = sndr "|" ref
        gsender[g] = sndr
        gref[g] = ref
        if (seq == 1 || gtime[g] == "") gtime[g] = sct
        gtot[g] = tot
        gpart[g, seq] = text
        gidx[g] = gidx[g] idx ","
        gcnt[g]++
    } else {
        g = "S" idx
        gsender[g] = sndr
        gref[g] = "00"
        gtime[g] = sct
        gtot[g] = 1
        gcnt[g] = 1
        gpart[g, 1] = text
        gidx[g] = idx ","
    }
}

END {
    for (g in gtot) {
        text = ""
        for (s = 1; s <= gtot[g]; s++) {
            k = g SUBSEP s
            if (k in gpart) text = text gpart[k]
        }
        if (text == "") continue
        print gsender[g] "\t" gtime[g] "\t" gref[g] "\t" gcnt[g] + 0 "\t" gtot[g] + 0 "\t" gidx[g] "\t" text
    }
}
