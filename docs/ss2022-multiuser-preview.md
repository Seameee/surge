# SS2022 多用户修复

预览版本 `3.7.8-preview.1`，分支 `fix/ss2022-multiuser`，不创建 Release。

## 症状

服务端已装 SS2022 并添加了用户（`用户 xxx 添加成功`），但客户端连不上，TCP 端口可达、握手后立刻断开。数据库里能看到每个用户的独立 PSK，客户端也确实用的那条 PSK。

## 根因

`gen_xray_ss2022_clients()` 早已存在，但 `add_xray_inbound_v2` 的 `ss2022` 分支没有调用它，生成的入站永远是：

```json
"settings": { "method": "...", "password": "<服务端PSK>", "network": "tcp,udp" }
```

没有 `clients`。于是：

- 用户的 PSK 只写在 db.json，从没进过 Xray 配置 —— 多用户功能完全是空转。
- 每个用户只能拿到自己的 PSK，而 SS2022 多用户的客户端凭据必须是 `服务端PSK:用户PSK`，两处都缺，必然握手失败。
- `ss2022.join` 导出的是安装时的单用户链接（只有服务端 PSK），加上多用户后同样失效。

## 修复

- `ss2022` 入站按官方多用户格式生成：`settings.password` 保留服务端 PSK，`settings.clients[]` 填各用户 PSK，`email` 为 `<用户名>@ss2022`（沿用流量统计口径）。
- 只有数据库存在 `users` 数组时才进入多用户模式。旧数据没有 `users` 数组时继续单用户，避免 `db_get_users_stats` 合成的默认用户把服务端 PSK 当成用户 PSK，导致现有客户端全部失效。
- `gen_ss2022_link` 支持 `服务端PSK:用户PSK` 拼接与用户标签；`_add_user` 添加 SS2022 用户成功后直接打印该用户可用于导入的节点。
- 新增 `_refresh_ss2022_join`，在每次 `generate_xray_config` 之后重算 `ss2022.join`：优先 `default` 用户，其次第一个启用用户。

## 验证范围

`tests/ss2022-users.sh` 覆盖：多用户 clients 与 email、禁用用户过滤、空 `users` 数组与旧数据（无 `users`）保持单用户、分享链接凭据段数、导出文件优先 `default`。

真实 V6VPS（Xray v26.11.9）实测：

- 配置生成后入站含 2 条 clients（`hezu@ss2022`、`default@ss2022`），与服务端时间戳同步正常。
- 用 sing-box 客户端实测：`服务端PSK:用户PSK` 两个用户均连通（rc=0）；只给服务端 PSK、只给用户 PSK 均失败（rc=35），符合多用户语义。
- `xray api statsquery` 能看到 `user>>>hezu@ss2022>>>traffic>>>downlink` 与 `user>>>default@ss2022>>>traffic>>>downlink` 独立计数，配额统计可正常工作。
- `ss2022.join` 的 V4/V6 链接均为两段凭据。
- Sub-Store 订阅里的同一条节点按新格式更新后，从另一台机器（HostDZire）用 Sub-Store 处理后的输出实测连通。

回归：`ss-legacy-users.sh`、`xray-user-regenerate.sh`、`user-socks5-routing.sh` 通过，`bash -n` 通过。

## 兼容性提示

进入多用户模式后，只用服务端 PSK 的旧客户端会失效（Xray 多用户模式下这是预期行为），需要改用 `服务端PSK:用户PSK`。
