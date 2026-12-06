#!/usr/bin/env bash
set -eu
repo=$(cd "$(dirname "$0")/.." && pwd)
script="${SCRIPT_UNDER_TEST:-$repo/vless-server.sh}"
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
CFG="$fixture"; DB_FILE="$fixture/db.json"; listen_addr=::
load() { eval "$(awk -v fn="$1" 'index($0, fn "() {") == 1 {on=1} on {print} on && $0 == "}" {exit}' "$script")"; }
for fn in gen_xray_ss2022_clients add_xray_inbound_v2 gen_ss2022_link _refresh_ss2022_join \
          _save_join_info db_get_field db_get_users_stats; do load "$fn"; done
_err() { echo "$*" >&2; }
_warn() { :; }; _ok() { :; }; _info() { :; }
db_ip_routing_enabled() { return 1; }
_is_snell_users_protocol() { return 1; }
is_standalone_protocol() { return 1; }
_listen_addr() { echo ::; }
_has_ipv6() { return 0; }
db_exists() { [[ "$2" == ss2022 ]]; }
db_get() { jq -c --arg c "$1" --arg p "${2%%_port_*}" --arg port "${2##*_port_}" \
    '.[$c][$p] | if type=="array" then .[] | select((.port|tostring)==$port) else . end' "$DB_FILE"; }
get_connection_addresses() { echo '192.0.2.1|2001:db8::1'; }
get_ip_suffix() { echo ''; }
get_xray_protocols() { echo ss2022; }
regenerate() { echo '{"inbounds":[{"tag":"untouched","protocol":"vless","settings":{"clients":[{"id":"keep"}]}}]}' > "$CFG/config.json"; }

# 1) 多用户：clients 只放启用用户，服务端 PSK 仍留在 settings.password
jq -n '{xray:{ss2022:{port:53059,method:"2022-blake3-aes-128-gcm",password:"server-psk",
    users:[{name:"default",uuid:"default-psk"},{name:"hezu",uuid:"hezu-psk"},
           {name:"blocked",uuid:"blocked-psk",enabled:false}]}}}' > "$DB_FILE"
regenerate
add_xray_inbound_v2 ss2022
jq -e '
    .inbounds[0].tag == "untouched" and
    .inbounds[1].protocol == "shadowsocks" and
    .inbounds[1].settings.password == "server-psk" and
    .inbounds[1].settings.network == "tcp,udp" and
    ([.inbounds[1].settings.clients[].password] == ["default-psk","hezu-psk"]) and
    ([.inbounds[1].settings.clients[].email] == ["default@ss2022","hezu@ss2022"])
' "$CFG/config.json" >/dev/null

# 2) 空 users 数组：不生成 clients，回落到服务端 PSK 单用户模式
jq '.xray.ss2022.users = []' "$DB_FILE" > "$fixture/db2.json" && mv "$fixture/db2.json" "$DB_FILE"
regenerate
add_xray_inbound_v2 ss2022
jq -e '.inbounds[1].settings.password == "server-psk" and (.inbounds[1].settings | has("clients") | not)' \
    "$CFG/config.json" >/dev/null

# 3) 旧数据没有 users 数组：必须保持单用户，绝不能把服务端 PSK 当作客户端 PSK
jq 'del(.xray.ss2022.users)' "$DB_FILE" > "$fixture/db3.json" && mv "$fixture/db3.json" "$DB_FILE"
regenerate
add_xray_inbound_v2 ss2022
jq -e '.inbounds[1].settings.password == "server-psk" and (.inbounds[1].settings | has("clients") | not)' \
    "$CFG/config.json" >/dev/null

# 4) 分享链接：多用户必须给出 "服务端PSK:用户PSK"，单用户只给一段
cred_multi=$(gen_ss2022_link 192.0.2.1 53059 2022-blake3-aes-128-gcm user-psk '' server-psk hezu)
cred_single=$(gen_ss2022_link 192.0.2.1 53059 2022-blake3-aes-128-gcm user-psk)
decode() { local body=${1#ss://}; body=${body%%#*}; printf '%s' "${body%@*}" | base64 -d; }
[[ "$(decode "$cred_multi")" == "2022-blake3-aes-128-gcm:server-psk:user-psk" ]]
[[ "$(decode "$cred_single")" == "2022-blake3-aes-128-gcm:user-psk" ]]
[[ "${cred_multi##*#}" == SS2022-hezu ]]

# 5) 导出文件跟随用户列表：优先 default，写成 server:user 两段
jq '.xray.ss2022.users = [{name:"hezu",uuid:"hezu-psk"},{name:"default",uuid:"default-psk"}]' \
    "$DB_FILE" > "$fixture/db4.json" && mv "$fixture/db4.json" "$DB_FILE"
_refresh_ss2022_join
link_v4=$(sed -n 's/^SS2022_V4=//p' "$CFG/ss2022.join")
[[ "$(decode "$link_v4")" == "2022-blake3-aes-128-gcm:server-psk:default-psk" ]]
[[ "${link_v4##*#}" == SS2022-default ]]
link_code=$(sed -n 's/^JOIN_V4=//p' "$CFG/ss2022.join")
[[ "$(printf '%s' "$link_code" | base64 -d)" == "SS2022|192.0.2.1|53059|2022-blake3-aes-128-gcm|server-psk:default-psk" ]]

echo "ss2022-users: ok"
