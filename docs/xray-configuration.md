# Xray 配置与运行

## 配置边界

普通模式使用 App 节点与智能/常规自定义路由；高级自定义是仍复用 App 节点的 JSON 模板；
专家模式使用自带节点的个人 Raw JSON。订阅完整配置使用独立 Remnawave 类型，固定或自动选中后执行整份提供方图，
不要求切到专家模式、不占用个人 Raw 配额。高级模板不提供逐字段表单，不与常规表单双向转换。
常规/高级自定义共用三份上限，已有记录类型不可切换。Raw 新增最多三份，旧库超额行完整保留、可选和可编辑。
持久化、升级和导入事务见 [数据管理](data-management.md) 与 [服务器及分享](subscriptions-and-sharing.md)。

普通运行直接构造 `XrayJson` 及嵌套模型，最终一次序列化；不先拼完整 Map 再 `fromJson → toJson`。
模型只定义必要字段及标准序列化，不承担构造或协议解析。节点 outbound 保持完整 Map。
高级模板/Raw 使用独立 Map 编译路径，分别按模板边界或完整配置保留用户字段，不经普通模型裁剪。
Raw 与提供方完整配置共用 VPN 必要配置补充和 Raw 运行注入，提供方另有入口适配；保存原图不写入运行字段。
编译器是纯值转换：不读库、分配端口、写文件或启动 Core；App 运行字段只由对应编译路径生成。

Xray 字段有效性以 libXray 为准，App 不重复维护协议、算法、网络、端口或重复 tag 等内核校验。
App 保留自身名称、资产数量/交换格式、文件链接安全、事务和平台网络策略检查。
分享解析/生成及测速直接采用 libXray 对应 API；手写节点、路由、Raw 保存使用 `testXray`。
连接启动不重复预检，实际加载、构造和启动错误由启动路径返回。

## 普通配置编译

自动或来源选择先按路由上限选择 1–3 个活动、可读取的普通接入节点；固定节点及全部使用 VPN 使用一个。
当自动或来源范围内的可用普通节点少于路由设定的入口数量时，自动按全部可用节点（1..N）降级连接，不因数量不足阻断启动。
已有成功延迟按耗时、ID 优先，全部未测、失败、超时或其它非成功结果统一排后按 ID 选择，不以测速结果限制启动。
连接前不发起、等待或重试节点测速，独立手动/后台测速不阻塞解析；当前快照存在可用普通节点即进入编译与启动。
只有普通候选为空时，才在同一范围内按 ID 升序选择首份可读取的活动提供方完整配置。
空范围允许沿原规则重试全局自动；固定普通节点的重试不引入提供方。
固定资源缺失、来源 mode 不兼容、最终出口缺失/自引用、取消、读取、配置、编译、权限或启动错误直接报告，不绕过前置检查或重试其它提供方。
完整配置不进入普通节点组合、最终出口或单 outbound 测速，也不与普通节点比较延迟。
自动或来源意图仍保存在设置中，实际选中的完整配置只进入运行快照，不改成固定选择。
全局回退仅在成功启动后提交自动选择；本次运行 metadata 保留原选择、来源名称快照和回退原因，旧 metadata 缺字段仍可读取。
已运行节点不因后台测速或订阅更新热替换；节点命名见 [服务器及分享](subscriptions-and-sharing.md)，
显示排序独立于自动候选选择，见 [数据管理](data-management.md#数据显示顺序)。

代理规则固定使用 `balancerTag: proxy`，单节点同样使用 balancer。selector 填完整运行 tag，
默认轮询使用 `roundRobin`，其 fallback 为第一条完整代理链，未命中走第一个 outbound。
可选最低延迟使用 `leastPing`；只有本次连接至少两条代理链时才启动观察，并在用户规则末尾为托管
`tunIn` 和已启用的 `app-lan-proxy` 添加代理兜底。其 fallback 为第一条完整代理链，无结果或全失败
仍尝试代理，由实际请求报告错误，不自动直连；单节点保留偏好但不额外探测。不为选路额外增加 loopback。
无最终出口时接入节点按顺序位于最顶部；普通连接计划设置最终出口时（适用于智能路由、全部使用 VPN、常规与高级自定义路由），每条接入各生成出口副本，
副本的 `dialerProxy` 指向对应接入，出口副本按顺序置顶，接入节点随后。
balancer 选择这些完整链路，接入选择排除最终出口；自定义路由文件本身不绑定、不导出具体节点或最终出口。
个人 Raw JSON 与提供方完整配置不应用最终出口，但保留已保存偏好供返回普通计划时复用。
系统出站随后追加，固定 tag 为 `direct`、`block`、`dnsOut`。
普通出站先移除原 settings/sockopt 的 `domainStrategy`，再按有效 [服务器拨号](#服务器拨号) 策略生成物理连接设置；
Raw 用户字段不适用此删减。

智能/常规自定义固定 `routing.domainStrategy: IPIfNonMatch`：域名首轮未命中再解析 IP 重匹配。
全部使用 VPN 为 `AsIs`，高级/Raw 保留用户值。App 生成规则省略可选 `type: field`。
智能路由把直连域名/IP 分别去重合并为一条规则，无条件时省略对应规则。
顺序为广告阻断、Windows 开关对应的 GitHub 代理、按需启用的 Google Play 代理例外、合并域名直连、合并 IP 直连。
Windows 服务直连使用 Microsoft/Bing 分类，同时优先代理 GitHub；该开关在所有平台显示。
「Google Play 走 VPN」仅在 Android 上显示及生效，默认关闭，已有设置缺少该字段时也按关闭读取。开关开启且 `directRegions` 包含 CN 时，
`full:services.googleapis.cn` 与 `domain:xn--ngstr-lra8j.com`（含下载子域名）使用代理。
同一规则派生代理 DNS 并先于宽泛 CN 直连匹配。移除 CN 后保留开关偏好，暂不生成例外。
开关只影响 Smart 运行配置；从 App 连接或重连时重新编译，快捷入口沿用最近一次生成的启动快照。
直连地区来自安装的官方分类与随包映射，Smart/Setup UI 均支持多选与显式清空，底层 `directRegions` List 合并编译所有选中地区的域名与 IP 分类。
这项直连规则配置与已退役的服务器地区筛选、节点出口地区缓存无关。广告、Google Play 走 VPN、FakeDNS 和 Fragment 默认关闭，其余智能开关默认开启；保留已保存值。

### DNS

智能和常规自定义分别保存代理/直连主 resolver 地址及同出口有序备用列表。
App 托管的缺省代理 resolver 与常规自定义直连 resolver 为 `tcp://8.8.8.8`，全部使用 VPN 同样采用该缺省代理 resolver。
智能路由的直连 DNS 支持 `directDnsMode: automatic|custom`，新建配置默认采用 `automatic`（随所选直连地区自动选择内置验证的地区 TCP DNS 预设，如 `CN` 使用 AliDNS `tcp://223.5.5.5` / `tcp://223.6.6.6`、`RU` 使用 Yandex DNS Basic `tcp://77.88.8.8` / `tcp://77.88.8.1`、`TW` 使用 TWNIC Quad101、`CA` 使用 CIRA Canadian Shield Private、`CZ` 使用 CZ.NIC ODVR；仅当所选直连地区唯一匹配一个地区预设时生效，未选地区、未匹配预设或同时命中多个不同地区预设时均回退 `tcp://8.8.8.8`，与地区勾选顺序无关）。
切到 `custom` 时使用用户保存的直连 resolver 列表，切换回 `automatic` 不清空已填自定义列表；升级前的旧配置与旧备份若包含显式 `dns.directResolvers` 或 `directDnsAddress` 且缺少 `directDnsMode`，按 `custom` 读取以保留原有地址。
全局缓存与相同出口备用均默认开启。智能直连 DNS 关闭保留已填值，运行不派生直连 DNS 匹配。
使用固定 `app-dns-proxy` / `app-dns-direct` tag 区分出口，DNS 规则来自同一份有序路由规则。
只投影无 IP/端口/网络/协议/系统/入站等附加条件的 proxy/direct 域名规则，因为查询不掌握后续连接条件。
代理例外先于宽泛直连分类；代理策略块末尾的真实 resolver 使用 `finalQuery`，不回退到直连 DNS。
“备用 DNS 使用相同出口”默认开启（含新建配置与缺省旧配置），直连 DNS 只尝试本策略 resolver，
不会在失败或空答案后切换代理 DNS 或 FakeDNS；显式关闭时直连失败可回退至真实代理 resolver，
在开启 FakeDNS 时仍通过显式代理块截断而不进入 FakeDNS。直连 resolver 不充当未匹配域名的通用备用。

普通设置保留 root `disableCache` 全局开关，resolver 只保存地址，其余参数沿用 Core 默认值。
普通设置不开放 resolver `timeoutMs/disableCache`、`expectedIPs/unexpectedIPs`、
`serveStale/serveExpiredTTL` 或 `enableParallelQuery`。
这些 Core 原生字段及 JSON 编辑提示保留，高级/Raw DNS Map 可配置，不受普通表单覆盖。
已保存的普通数据库配置在内部读取时剔除旧字段；外部普通导入仍明确拒绝这些超出边界的字段，
避免静默丢失用户配置。Geodata 资源引用仍沿用依赖扫描与分享附件。

全部使用 VPN 的业务 DNS 只走代理，非 A/AAAA 的 `dnsOut` 转发同样走代理；
按需生成的服务器域名引导 DNS 独立直连，见 [服务器拨号](#服务器拨号)。
智能与常规自定义各自保存“其它 DNS 查询”策略，缺省为代理，包括旧设置和旧普通分享。
A/AAAA 始终劫持到内置 DNS；其它记录可选代理、显式直连或返回 NOERROR 空答案。
App 生成的 `dnsOut` 使用 `settings.rewriteNetwork: tcp`，前置 `domain:_dns.resolver.arpa` 的 `SVCB`（`qType: 64`）`return`（`rCode: 3` NXDOMAIN）规则以阻止系统通过 RFC 9462 DDR 自动升级脱离 53 端口；其余转发查询转换为 TCP DNS，
响应按客户端原来的 UDP/TCP 格式返回；仅改写传输网络，保留原目标地址、端口与所选出口。
返回空答案的策略不因此建立上游连接；该转换也不会使 HTTP 代理支持通用 UDP 或 QUIC。
代理保留原查询目标，经 `app-dns-forward` loopback 和前置同名入站规则进入已有 `proxy` balancer，
不改用代理 resolver 地址，也不受智能直连 DNS 开关影响；局域网 resolver 需用户自行选择可达的出口。
该辅助出站不进入节点映射或观察范围，不监听端口；普通代理选路失败不隐式回退 direct。
普通模式的查询地址族仍由 App IPv6 设置管理，不额外生成根级 hosts/queryStrategy。
高级模板和 Raw 不应用这些普通 DNS 设置；模板 DNS 保持其原有管理边界。
Raw 与提供方完整配置缺少 Core DNS 服务器时，使用[完整配置的 VPN 适配](#完整配置的-vpn-适配)中的隧道 DNS 缺省策略。
显式保存的 resolver 地址保持原值；调整缺省值不扫描或改写数据库、分享配置、订阅原文或已有启动请求，
也不清空、失效或重新生成保存的启动缓存。Widget/控制中心仍原样复用上次保存的请求，
后续由 App 正常连接时才按当次设置重新编译。

### 服务器拨号

服务器拨号为本机平台策略，统一用于智能、常规自定义和全部使用 VPN，不按路由配置另存一份。
默认系统解析且 Happy Eyeballs 关闭，保留原 `AsIs` 拨号路径，不新增引导 resolver；
未保存过新设置的用户不会因此改变服务器地址解析。Raw、Remnawave 完整配置与高级模板不应用此全局设置，
保留各自编译边界，也不因保存停用偏好而重连。

显式策略使用 Core DNS 解析服务器，可选择地址族或地址族优先次序；`Use` 策略解析失败仍可能回退系统解析，
不承诺严格禁止另一地址族。拨号策略、`dns.queryStrategy` 与路由匹配的 `routing.domainStrategy` 是不同层次，
不互相替代。Happy Eyeballs 只在 IPv6 开启且选择系统默认或双栈解析时应用，系统默认同时开启它会使用 `UseIP`。
App 设置 250 ms 竞速延迟，其余竞速参数由 Core 管理；关闭开关不移除系统拨号器自身的双栈回退。
关闭时清理托管物理连接中原有的 HE 设置，包括 XHTTP 实际下载连接和 Fragment 辅助出站；
系统默认策略仍不新增引导 DNS，也不因此覆盖其它 socket 字段。
单地址族与有先后顺序的解析不应用此开关，但保留保存值，IPv6 交互见 [IPv6 策略](#ipv6-策略)。

运行副本只修改实际打开物理 socket 的代理出站，不改 TLS SNI、HTTP Host 或存储中的节点原文。
代理链的后续节点继续由上游代理解析，策略落在物理接入；使用 Fragment 时落到最终辅助出站。
XHTTP 独立下载按实际生效的配置对象处理自己的地址与 socket，`extra` 替换和 `penetrate` 继承沿用 Core 语义；
XDrive fronting 使用实际物理地址；Google Drive、S3 和 DB 的端点见 [XDrive](#xdrive)。
普通 direct 出站和无物理拨号的中间链不统一覆盖。
WireGuard 使用 `peers[].endpoint` 的 host，保留其端口、本机隧道地址与 `remoteDNS`。
Core 在发送 UDP 前使用 WireGuard 自身的 socket 策略本地解析 peer，即使通过代理链也应用地址族策略与引导 DNS；
其 UDP 连接不应用仅适用于 TCP 的 HE 竞速，共享 Fragment 的 TCP 连接仍可使用 HE。

显式拨号需要解析域名时，App 从实际物理端点收集去重后的精确域名，前置专用 bootstrap resolver，
TUN 使用隧道 DNS 的 IPv4 地址和启用时的 IPv6 地址生成 TCP resolver；桌面代理使用 App 默认 resolver，
不读取停用的 TUN DNS 草稿。引导解析用独立 tag 的前置规则固定直连。
TCP URL 的 IPv6 host 使用方括号；系统隧道 DNS 字段继续保存 IP 字面量，不写入 `tcp://`，原生 DoT 设置独立生效。
这些精确匹配不成为通用备用，最后一个引导 resolver 截止普通代理/FakeDNS 回退，
避免连接代理前又经该代理解析其地址。匹配按域名而非请求调用者区分，App 查询恰好相同域名时也使用引导 DNS；
这会优先于该域名原有的业务 DNS 规则。仅 IP 字面端点不增加引导 resolver 或规则。

设置保存在现有连接配置 JSON，无需改变数据库结构；运行使用启动时快照。
未连接时保存不启动 VPN；已连接且有效值变化才确认并先停后启，取消不保存。
不同偏好产生相同有效值时仅保存，下次切回适用条件再使用原选择；其它平台策略仍独立按原规则比较并重连。

### FakeDNS

智能与各常规自定义分别保存 FakeDNS 开关，全部使用 VPN 不受影响。
开启后添加 `app-dns-fake`，直连域名仍使用真实直连 DNS，其余经 dnsOut 的 A/AAAA 可返回虚拟地址。
代理域名块按 FakeDNS、真实代理 resolver 排列，只在最后一个真实 resolver 截断，
`IPIfNonMatch` 的真实解析跳过 FakeDNS 后仍有真实 resolver。连接仍按完整规则，不保证拦截应用自带 DoH/DoT。
普通池为 `198.19.0.0/16`、`2001:2::/48`，各 32768，始终成对生成；IPv6 关闭时由 DNS `UseIPv4` 限制查询。
FakeDNS 池独立于 TUN 接口地址，后者继续使用 `fc00::1/64`。
托管入站默认 HTTP/TLS/QUIC 嗅探增加 `fakedns` 以还原域名。

高级/Raw/Remnawave 的显式池和 DNS 保留用户配置，根级 `fakeDns`/`fakedns` 两种写法均识别。
Raw 只给新建 tunIn 添加默认还原，已有 sniffing 不自动修改；高级模板省略 sniffing 时使用默认值，显式填写整对象保留。
池映射随 Core 销毁，重启后的缓存虚拟地址可能无法还原；App 不清系统 DNS 缓存或改用户排除路由。

### 嗅探

智能/常规自定义共用 `RoutingSniffingSettings`，用于托管 TUN、MSIX 私有 SOCKS 与普通 LAN SOCKS。
默认 enabled=true、routeOnly=false，识别 HTTP/TLS/QUIC；metadataOnly=false。
页面开放启用、仅用于路由；metadataOnly 位于更多项，开启后不读取 HTTP/TLS/QUIC 内容。
停用时保留 routeOnly/metadataOnly 偏好；FakeDNS 要求嗅探开启。
普通模型和表单不保存 `domainsExcluded/ipsExcluded`，高级/Raw 原生支持及 JSON 字段提示保留。
旧 Smart 设置、本机普通数据库与备份内部读取忽略这些退休字段，不改原文；外部普通 JSON/分享导入仍拒绝。
高级/Raw 中匹配 FakeDNS 域名或池的排除规则可能阻止目标恢复，不由普通表单改写。
高级模板显式 sniffing 完整保留，省略沿用默认；Raw 的原对象不由普通设置覆盖。

### 运行自动选路

轮询/最低延迟属于每份智能/常规配置，独立于连接前节点选择和手动测速。运行仅观察本次已选代理链，
无最终出口观察 `app-entry-i`，有最终出口观察 `app-exit-i`，覆盖出口、接入和 Fragment 的完整链路。
selector 与 subjectSelector 来自实际完整运行 tag，不把辅助出站混入。代理 DNS 使用相同 proxy balancer；
直连 DNS 仍走 direct。新连接按观察结果选择，既有 TCP/UDP 会话不迁移，不把全列表节点动态加入 Core。

默认探测 URL 为 `https://www.google.com/generate_204`，间隔 60s，并发探测开启。
普通页面提供 30/60/300 秒，导入/高级参数接受至少 10 秒的有限 Go duration；URL 必须为合法 HTTP(S)。
停止/重连后的旧观测不混入新运行。连接页复用 metrics 展示链路未知、可用、失败、延迟和最近探测时间；
无报告或 metrics 暂不可读显示未知，不判定 VPN 已断开，不写入手动测速缓存。
Alive 只表示探测 URL 的 HTTP 可达性，不表示 Netflix 解锁、AI 服务可用、带宽或已有连接实际出口。

### Fragment

智能与各常规自定义分别保存 Fragment 开关，默认关闭，全部使用 VPN 不受影响。
开启时使用 `protocol: freedom`、`tag: fragment` 的辅助出站；新生成的默认配置使用
`streamSettings.finalmask.tcp` 中的 `type: fragment`，其 settings 为
`packets: tlshello`、`length: 100-200`、`delay: 10-20`。
运行把接入节点接到该出站；设置最终出口时链路保持 `最终出口 → 接入 → fragment`，balancer 仍选择完整链路。
Windows/Linux 的 fragment 物理连接使用当前会话的自动出口。

常规路由导入后保留辅助出站的自定义参数，编辑其他字段不重写它们。
高级模板存在该 freedom 出站即开启，填槽时自动接入所选节点，参数仍由模板管理。
旧 `settings.fragment`、`settings.noises` 仍交由 Core 处理，不对已保存的常规/高级、节点、Raw 或提供方配置
执行批量迁移；重新开启 Fragment 建立默认 helper 时使用新格式。
Raw 与提供方保留用户链路，App 不根据 fragment tag 自动接线。

### XDrive

手动添加节点 JSON、节点 JSON 编辑和 Raw/提供方完整配置保留 XDrive 原生传输 Map。
普通订阅及普通粘贴的节点解析仍经过 libXray 的节点投影，该路径不支持 XDrive；
JSON 提示与手动配置支持不表示这些解析入口支持相同传输。

S3 backend 使用 `xdriveSettings.service: s3`，完整桶 URL（路径式或虚拟主机）位于顶层 `xdriveSettings.endpoint`（旧 `remoteFolder` 为兼容别名）；可选 `s3` 对象包含 `region`（缺省 `us-east-1`）与 `prefix`（对象键前缀）。
DB backend 使用 `xdriveSettings.service: db`，顶层 `endpoint` 支持 `mysql://`、`postgres://` 与 `redis://` URL，可选 `db` 对象配置连接池、预取与前缀。
凭据、endpoint 及 VLESS encryption/mux 的有效性统一交由 libXray，App 不补凭据或复制校验器。

Google Drive、S3 和 DB 的普通显式服务器拨号从实际物理端点生成精确 bootstrap DNS。
有显式 `streamSettings.address` 时优先使用该地址。否则 Google Drive（`service: google-drive`）使用 `oauth2.googleapis.com` 和
`www.googleapis.com`，S3 与 DB 从顶层 `endpoint`（为空时回退 `remoteFolder`）提取 host。
IP 字面量不产生域名引导规则。
端口、URL 路径、TLS SNI、HTTP Host 和保存的节点原文不改写，链式出站仍由实际物理入口承担拨号策略。
Raw、提供方和高级模板继续遵循各自边界，不应用全局服务器拨号。

## 常规自定义路由

`RoutingProfile` 经 Base64 解码为 `XrayJson`，再转换 `RoutingProfileState` 供业务/UI 使用。
持久化/导出的 outbounds 以 1–3 个空接入槽开始，随后可有一个 [Fragment](#fragment) freedom 辅助出站；
其它非空节点（含 direct/block）拒绝导入，不兼容转换。
direct/block 只在校验/运行时生成，规则的动作引用保留。名称存于表列，交换 JSON 根部可用 `name`。

规则支持域名、目标 IP、目标端口、网络、协议和 localOS；不同条件为 AND，列表/反选遵循内核语义，建议填单一条件。
名称使用 `ruleTag`，顺序决定匹配，无自定义停用字段。
动作仅 `balancerTag: proxy` 或 `outboundTag: direct|block`。
协议是嗅探到的流量协议而非节点协议；localOS 是 Core 所在系统。
逐条域名/IP 输入使用实际安装 Geodata 补全；协议/系统位于“更多匹配条件”，已有值展开并保留。
普通模型不开放 process、来源 IP/端口、HTTP attrs 或额外入站等高级匹配。
不支持的结构拒绝导入，不静默丢字段；更多能力使用高级模板或 Raw。

DNS 使用标准 servers，固定 proxy/direct tag 保存主 resolver 与有序备用地址，
root 保存全局缓存和同出口备用；`app-dns-fake` 表示 FakeDNS。运行池、domains、派生
finalQuery 和平台 queryStrategy 编译时产生，不另存第二套规则。旧单直连地址读入主直连 resolver。
嗅探通过唯一 `inbounds:[{tag:"tunIn",sniffing:{...}}]` 占位保存，开放 enabled/routeOnly/metadataOnly，
destOverride 由 App 固定管理；普通文档不开放实际监听、平台 settings 或嗅探排除列表。
选路通过唯一 tag 为 proxy 的 strategy.type，以及 observatory 的 probeURL/probeInterval/enableConcurrency 保存；
运行 selector/fallback/subjectSelector 由 App 生成，导出不包含它们。
其它 DNS 查询缺省代理；显式直连/空答案通过空槽及可选 Fragment 后的受控 `dnsOut` 辅助出站保存，
只含 A/AAAA hijack 和 direct/return 两条固定规则，不包含 socket、改写目标或运行 loopback。
其余缺省沿用原默认；不支持的结构仍明确拒绝，不依赖数组位置标记 DNS resolver 角色。
`geodata.assets` 仅为交换依赖元数据，导入后从存储 JSON 删除，省略默认文件，详见 [数据管理](data-management.md)。

规则子页只改草稿，不重复验证内核字段。保存/导入用 freedom 占位替换空槽，补齐相同 proxy balancer、
Observatory、direct/block、DNS 和资产路径，再由 libXray 构造验证；嗅探保留在安全 SOCKS 投影中，
移除真实 TUN/平台依赖，不选真实节点、不启动 VPN。
依赖发布和失败回滚复用导入事务，实际节点组合由运行 Core 处理。

## 高级自定义路由

高级模板保留 Map，类型存于 `RoutingProfile.advanced`，不嵌入 JSON；共享名称、数量和保存流程。
outbounds 以 1–3 个连续空槽开始，后续只开放 freedom/blackhole/dns/loopback 辅助出站。
运行以真实节点替换槽并置顶（设置最终出口时，出口副本置顶、接入节点随后且接入可选 Fragment），随后用户辅助出站，最后 App direct/block；固定节点选择替换整个槽区。
App 添加 proxy balancer、完整 selector 与运行观测范围（有最终出口时指向完整出口链路）。模板有限开放 strategy.type 的
roundRobin/leastPing，以及 observatory 的探测 URL/interval/concurrency；selector/fallback/subjectSelector
仍由 App 生成，不能定义任意额外 balancer。轮询 direct 回退，最低延迟回退首条完整代理链。
模板不能定义 direct/block/proxy 或引用内部 app-entry/app-exit tag，dialerProxy 不支持 balancer。
loopback 的 `settings.inboundTag` 必须与自身 tag 同名，以该标签重新进入路由；
它不监听端口、不创建真实入站，转发规则可用同名 `inboundTag` 选择 `proxy` balancer。

模板完整管理 DNS、routing.domainStrategy、rules 顺序与 ruleTag，不隐式补 DNS server、53/853 规则。
新建模板的默认 Core DNS 为 `tcp://8.8.8.8`，`dnsOut` 前置 `_dns.resolver.arpa` `SVCB`（`rCode: 3`）拦截并劫持 A/AAAA，
其它记录以 `rewriteNetwork: tcp` 保留原目标转发。`dnsOut` 的 `dialerProxy` 指向 `dns-forward` loopback，
最前的同名入站标签规则再交给 `proxy` balancer，沿用单节点或多接入节点的代理选路。
这里 DNS 规则的 `action: direct` 表示转发原查询，出口仍经上述代理链，不是网络直连。
已保存模板原文不改写，其显式 DNS、drop/return 或其它查询策略保持原值。
轮询不追加兜底；最低延迟只在用户规则之后为托管 tunIn 和启用的 app-lan-proxy 增加代理兜底。
额外高级入站由模板显式使用 balancerTag:proxy，不自动纳入兜底。
App 管理日志、metrics、统计、policy、env、运行 balancer/observatory 范围、出口网卡和 DNS 查询策略。
额外入站开放 socks/http/tunnel；tunIn 只开放 tag/sniffing，平台部分由 App 生成。
额外规则开放 inboundTag/localIP/localPort/process，不开放 source/sourceIP/sourcePort、attrs 或 user。
`process` 交由绑定 Core 做本机进程反查，仅适用于 OneXraySE TUN、Windows EXE（TUN／代理）、Windows MSIX 代理与 Linux 同用户可读进程；
macOS App Store 版、OneXraySE 沙盒代理、Windows MSIX TUN（经 Vole 转发）以及 iOS／Android 均不生效；
DNS 无法按进程分流，且 macOS／Linux 进程扫描开销、系统 XPC／Helper 子进程及 FakeDNS 搭配直连的风险由高级用户自行评估。
辅助出站 streamSettings 开放 sockopt.dialerProxy，Freedom 辅助出站另可配置 finalmask，内部 mask 设置由 Core 校验。
不因此开放节点的 network/security 或物理接口覆盖；其他当前字段边界由模板解析器维护，不推广到完整 Raw。

校验使用同一填槽逻辑与本地 freedom，保留 DNS/辅助出站/额外入站/规则，tunIn sniffing 用安全 SOCKS 验证。
不测速、不 Start、不加启动预检；保存、依赖发布、回滚与普通路由共享。
导出只含槽和用户配置，依赖声明仍仅为交换元数据。

## 完整配置的 VPN 适配

个人 Raw 与提供方完整配置在深副本上共用 `VpnConfigAdapter`，补齐 VPN 入口与 DNS 链路，并将单元素旧版出站 `settings.vnext[0]`（VLESS/VMess）与 `settings.servers[0]`（Trojan/Shadowsocks/SOCKS/HTTP）扁平化为 Xray-core v26 `settings`；多元素数组、畸形容器或与扁平字段冲突的旧字段保持原样交由 libXray 报错，持久化原文不改写。已有普通节点在运行编译、校验、测速与标准链接导出深副本上应用同一扁平化兼容（导出边界见 [分享与订阅](subscriptions-and-sharing.md)）。
高级模板不使用这套补充；普通模式继续按自身 DNS 与路由设置编译。
已有节点、首出站、代理链、业务规则、balancer、observatory 和显式 DNS 保持原有语义，新增辅助出站追加到末尾。

可移植适配按需补充 `tunIn`，新建时使用现有默认嗅探及 FakeDNS 识别；已有入口的 sniffing 保留。
若已有显式单值 `port: 53` 的规则，且 `inboundTag` 缺省、为空列表或包含 `tunIn`，即尊重该 DNS 声明。
判断接受数字或字符串 53，不推断 network、domain/IP 条件、端口范围、规则优先级或目标协议是否覆盖全部 DNS。
缺少声明时复用第一个 DNS 出站，或新增一个，再前置限定 `tunIn + TCP/UDP 53` 的规则。
已有 DNS 出站的设置与目标不改写；新建 DNS 出站前置 `_dns.resolver.arpa` `SVCB`（`rCode: 3`）拦截并劫持 A/AAAA，其它查询类型直连转发，
使用 `rewriteNetwork: tcp`，通过专属 `app-vpn-dns-direct` freedom 出站拨号，不依赖用户代理链。
Raw 新建 DNS 出站使用 `app-vpn-dns`，提供方沿用 `app-remna-dns`；复用无 tag 的 DNS 出站时补上对应 tag。
这些补充不增加通用代理、DoT 或 TUN catch-all 规则。

运行编译时，`dns` 缺失或为 `null`，以及 `dns.servers` 缺失、为 `null` 或空列表时，
TUN 使用本次隧道 IPv4 DNS 和启用 IPv6 时的隧道 IPv6 DNS 补齐服务器；桌面代理使用 App 默认 IPv4/IPv6 resolver。
启动准备、Raw 语义比较与有效设置比较共用该投影，保留同一对象的 hosts、缓存及其它字段。
补齐的 Core resolver 使用对应 IP 的 TCP URL，系统隧道 DNS 字段仍为 IP 字面量。
新增服务器使用 `app-vpn-default-dns` tag，并用限定该 tag 的前置规则直连 `app-vpn-dns-direct`，
避免连接域名代理前又通过该代理解析地址。仅 App 新增的缺省 DNS 采用此出口；
已有非空列表完整保留，包括显式 `localhost`、DoH 和 FakeDNS，查询地址族仍由 App 平台策略管理。
错误类型不转换成缺省配置，继续交给 libXray 验证。

保存校验和复制/分享复用可移植适配，不写入本机 DNS、TUN FD、运行端口、资源路径或网卡。
运行注入只改副本；`app-vpn-dns-direct` 与 `app-vpn-default-dns` 为 App 补充 DNS 使用的保留 tag。
需要补缺省 DNS 时，保存与导入同步检查这两个 tag 的冲突，不在校验副本中注入本机或占位 DNS。
系统 DNS、Core DNS 与 Go resolver 属于不同层次，补齐 Core DNS 不表示接管应用自带 DoH/DoT。

## 提供方完整配置

`CoreConfigType.Remnawave` 归属于订阅，每项数组对象是一条完整配置。名称与来源身份在行元数据保存，
固定选择或自动选择均编译一份完整图，不按 App 接入数量拆分、测速或拼节点；缺行、来源或 mode 不兼容明确失败。
服务器和托盘仍只提供原有选择入口，完整配置来源可以浏览并逐项固定选择；自动选择策略固定，不新增选项。
导入和双缓存合同见 [订阅](subscriptions-and-sharing.md#完整-xray-json)。

运行顺序为提供方原始配置 → `RemnawaveAdapter`（包含共享 VPN 适配）→ 共享 Raw 编译。适配和编译只修改深副本，
Raw 管理资源路径、Geodata、日志、metrics、stats/policy、IPv6 DNS 查询策略、物理网卡、端口与平台 TUN 字段。
不叠加 Smart/Custom 业务规则、地区直连、App Fragment 或 LAN 共享。
已有入站/出站的相对顺序、原 routing 规则顺序/domainStrategy、DNS、balancers、observatory 和链式引用保留，
仅调整接入 TUN 的 tag 与直接相关的入口规则，按需增加系统入口、出站及 DNS 规则；
共享 Raw 的 App 托管字段仍按下节覆盖，不能把运行称为原文逐字透传。

`RemnawaveAdapter` 在共享 VPN 适配前处理提供方入口与必要系统出站，保存校验、运行、复制个人 Raw 和完整分享使用同一适配：

- 已有 `protocol=tun` 时优先复用 `tag=tunIn` 的入站，否则复用第一个 TUN。保留其位置、设置和 sniffing，
  将选中入口的 tag 统一为 `tunIn`，只在 `routing.rules.inboundTag` 中同步原 tag。
  没有 TUN 才在入站首位新建。平台字段仍由共享 Raw 注入，Android/Apple 使用原生 FD，MSIX 使用私有 SOCKS/TUN 后端。
- 新 TUN 沿用 Raw 的默认嗅探与 FakeDNS 识别；第一个 SOCKS/HTTP 入站提供 sniffing 时，
  将该对象完整深复制到新 TUN，保留显式关闭等设置。已有 TUN 不从其它入口复制或补充 sniffing。
  原 SOCKS/HTTP 入站保留，限定这些入口的规则向 `inboundTag` 补 `tunIn`，其它条件与原 tag 保留。
- 按 tag 检查 `direct` 和 `block`；已有定义保留，缺少时分别在末尾补 `protocol=freedom` 和 `protocol=blackhole` 出站。
- 随后复用[完整配置的 VPN 适配](#完整配置的-vpn-适配)，按需补充 DNS 出站和入口规则；设备 DNS 缺省在运行编译时补齐。
- 适配后的配置交由既有 libXray 校验与启动流程处理。除接入 TUN 的入口规则外，不重写其余图的 tag、
  链式引用、balancer selector 或观察 subjectSelector，不增加第二套内核合法性校验或通用补全。

`IPIfNonMatch`、默认首出站和 provider 已有兜底仍遵循 Core 语义；App 不把 balancer 存在当作默认出口。
按需新增的 DNS 规则只接管 TUN 的 TCP/UDP 53；其它流量保持 provider 业务规则，不补通用 proxy/direct/DoT 或 TUN catch-all。

编译结果和 start metadata 保存 profile ID/source ID/name/type 及节点 source ID，用于运行态还原与识别订阅更新是否影响当前会话。
更新和 mode 切换不热替换运行（刷新命中运行中订阅时由用户确认是否重启）；连接页仍使用启动时名称快照。App 路由控件停用并解释偏好保留，
Smart/Custom 保存只更新未应用偏好，不为提供方会话重连；平台隧道等有效设置仍沿原确认重连规则。
提供方内部 balancer/observatory 由 Core 执行，不显示为 App 手动延迟或普通自动链路观察。

## Raw JSON

Raw 保存原文，不经过 `XrayJson` 或常规 State，运行只改深副本。
App 共用[完整配置的 VPN 适配](#完整配置的-vpn-适配)，接管 tunIn 的有限平台设置、metrics、统计、日志、
DNS 查询策略、资源路径及出口网卡；其余内容保留。Raw 只补新增配置实际引用的辅助出站，不统一补 direct/block。
不允许额外 TUN、重复 tunIn 或占用 App 保留端口。运行端口分配避开用户入站及本地 HTTP API 的保存端口；
完整 Raw 不应用局域网共享设置，也不为共享预留端口或限制其入站 tag。

Core 的 `geodata` 定时任务在校验和运行副本中移除，文件下载及索引仍由 App 管理；路由交换的 `geodata.assets`
仅为依赖元数据。Core 调度器的 `.dat` 后缀、最多 100 项、最短一分钟及单次 256 MiB 限额只适用于该调度器，
不作为 App 下载器的新限制，也不向交换元数据增加 cron/outbound 设置。

已有 tunIn 保持数组位置、sniffing（含缺省/关闭）和非托管设置；仅覆盖 name、mtu、gateway、dns、
autoSystemRoutingTable、autoOutboundsInterface。原生 TUN 平台生成六项，Apple/Android 仅 name/mtu，移除其余托管项。
无 tunIn 才新建。MSIX 转为私有 loopback SOCKS，保留不需转换的内容。
Windows EXE 默认补 autoSystemWfpBlockLeak，显式列表保留；Linux autoSystemDnsToGateway 保留用户值。
来源 `env` 中的 `xray.tun.fd` 和 `XRAY_TUN_FD` 在校验与运行副本中删除，Apple/Android 原生启动时注入本次真实 FD；
其它未知 env 保留，桌面配置不携带来源中的旧 FD。
系统 DNS/TUN 特定要求见 [隧道与平台策略](#隧道与平台策略)。

iOS 模拟器完全由 Swift 判断，将 tunIn 转为 SOCKS，原子写回 run/start.json，再用同一 coreInvokeText 调用 libXray。
写入失败不启动，数据库/编译输入不变；状态使用 getXrayState 和原生通知，启停直接调用 libXray。
真机和 macOS 使用系统 VPN，Dart 无 debug 模式分支。

保存校验先应用同一可移植 VPN 适配，再裁剪 App 托管项：去除下载任务/metrics，关闭日志与采集，tunIn 转最小 SOCKS 但保留待检 sniffing。
保留用户节点、路由、DNS 和必要模块依赖，stats 使用最小对象避免 API 假错误；不删除整个 policy/DNS/streamSettings。
原文及运行配置不受投影影响。
`testXray` 执行 LoadConfig → New → Close，不 Start；允许进程级副作用，不做环境快照恢复。
通过只证明投影能构造/关闭，不保证监听、TUN、授权或连通性；必要本地文件缺失直接报错，不下载兜底。
同进程已有受管理 Core 时 testXray 拒绝，需重连的编辑遵循先停后校验，不绕过生命周期。
Android VPN 的 :native、Apple 真机 extension 和桌面 session Core 与 UI 的串行 Invoke 通道隔离，
因此不按全局 VPN 状态预先禁止完整订阅校验；iOS Simulator 的代理 Core 可在同一 App 进程，仍保留已有拒绝。
刷新通过不表示真实 VPN/网络/平台已验收，需对应环境验证隔离及当前会话持续运行。

## 局域网代理共享

共享开关和端口保存在设备的平台策略中。共享默认关闭，端口默认为 `11024`。
「认证」区块独立设置用户名和密码。认证默认关闭，旧配置缺少该设置时也按关闭处理。
这些设置独立于智能路由、自定义路由和 Raw 原文。
开启共享后，App 下次启动或重连时会为普通和自定义路由（含高级模板）编译一个 `app-lan-proxy` SOCKS 入站，
固定监听 `0.0.0.0`。HTTP（含 CONNECT）和 SOCKS5 共用端口，开启认证时使用同一组用户名和密码。
UDP 使用 SOCKS5 UDP ASSOCIATE。Core 动态分配 UDP 中继端口，仅放行 `11024/UDP` 无法保证 UDP 连通。

客户端需填写共享设备的网络地址和端口。认证关闭时，其他应用可探测并使用共享代理，并据此推断 VPN 使用情况。
认证开启后，使用代理需要凭据，监听地址和端口仍可被探测。HTTP 和 SOCKS5 的认证不会加密本地传输，请在可信网络中使用共享。
认证开关和凭据留在本机。源设备开启认证时，备份中的共享设置只包含端口，恢复时沿用目标设备自己的共享开关。
传给 Xray 的凭据会包含在生成的运行 JSON 中。
App 的 HTTP API 和 metrics 仅在 loopback 监听。共享流量按编译后的路由转发，未强制设为走代理，用户的 `inboundTag` 保持原值。
仅匹配 `tunIn` 的规则不覆盖共享入站。托管嗅探按需还原 FakeDNS 域名。

保存共享开关、端口或凭据仅写入平台策略。当前 VPN 和监听器继续按已加载的配置运行，
`run/start.json`、Apple Provider 请求及按需规则继续使用已生成的内容。保存时无重连提示，也不写入后台启动保护标记。
App 下次编译新配置启动或重连时才应用改动。此前，Widget、Tile、Android 自动化和 Apple 按需启动沿用上次生成的配置及其共享设置。
关闭共享开关后，当前监听器继续运行至 VPN 停止。停止只关闭本次运行的监听器，后续后台启动仍可复用已保存的输入。
其他平台策略继续沿用各自的重连规则。

在完整 Raw JSON 或提供方配置模式下，共享设置仅保存供其他模式使用。运行图不添加共享入站，也不检查共享专用的 tag 或端口冲突。
选中或正在运行提供方配置时，跳过非活动高级模板的冲突检查。共享端口范围为 `1024–65535`。
在适用模式下，开启共享时检查保存的 HTTP API 端口及所选高级模板的入站端口和 tag，保留用户入站。
修改 HTTP API 端口时也会避开已开启的共享端口。实际端口占用由 Xray 在启动时报告。
这些检查只作用于待保存的设置，当前会话继续使用已加载的配置。

跨平台界面和配置的实际可用性以设备验收为准。Apple 将 Packet Tunnel Provider 托管网络监听器或代理服务器列为不受支持的用法，
扩展实现仍面临平台支持和审核风险。iOS 主 App 也无法可靠地在后台长期运行代理。
跨设备连通性、UDP、防火墙、锁屏和不同签名渠道均需在对应平台验收。
参见 [Apple TN3120](https://developer.apple.com/documentation/technotes/tn3120-expected-use-cases-for-network-extension-packet-tunnel-providers)。

## 隧道与平台策略

桌面运行方式为 `captureMode: tun|proxy`，缺省 `tun`，独立于 Windows EXE/MSIX 与 macOS 普通版/SE 发行形式。
`proxyPort` 缺省 10808，固定为可配置的 1024–65535 loopback 端口；占用或与运行、Raw 入站、LAN 共享及本地 API 冲突时明确失败，不自动换端口。
`autoSetSystemProxy` 缺省关闭。三项均为本机偏好，备份不导出、恢复保留目标设备值；移动端始终使用 TUN。
新启动请求显式携带实际运行方式，旧请求缺字段仍解释为 TUN，不根据 socksPort 或当前偏好改写旧输入。

代理方式以私有 HTTP/SOCKS5 混合入站替代托管 `tunIn`，保留其 tag、路由、节点、metrics 与统计；不生成托管 TUN/WFP/系统路由/系统 DNS 接管或强制出口网卡。
LAN 共享保持独立入口。高级模板、Raw 与提供方完整图只适配运行副本，额外 TUN 或端口冲突明确拒绝，存储原文不变。
代理的 App 缺省 DNS 与节点域名引导解析独立于 TUN 草稿，使用既有默认 resolver；显式 Raw/提供方 DNS 保留原值。
WireGuard 在代理运行副本使用 `noKernelTun: true`，防止已有 NET_ADMIN 触发内核 TUN；Raw/完整图显式要求 kernel TUN 时报告不兼容，不改写原文。
代理只覆盖显式使用入口或遵从系统代理的应用，不承诺全部 UDP、DNS 或任意应用均被接管。
桌面代理激活期间，App 自身通过 `NetClient` 与 Geodata 下载发起的非 loopback HTTP/HTTPS 请求（含 Windows EXE 更新检查与安装包下载、订阅更新、Geodata 更新）自动经由当前本地代理出口，并按当前路由规则分流；本地 metrics 与首次引导地区探测仍保持直连。

macOS 普通版与 SE 使用同一套 Swift helper 源码，通过私有 socketpair 控制现有 libXray API；Runner 的测速/构造校验使用自身 libXray，不与长驻 Core 同进程重叠。
TUN 的 `run/start.json` 与代理的 `run/proxy-start.json` 独立保存，互不覆盖；代理结束后保留的系统 VPN profile 仍使用上一次有效 TUN 输入。
隧道 provider 与原生 VPN 启动入口在任何网络设置变更前拒绝代理或未知模式；旧请求未携带模式字段时仍按 TUN 读取，不迁移或重写缓存。
普通版 helper 为 `net.yuandev.onexray.helper` / `OneXraymacOSHelper`，SE 为 `net.yuandev.onexray.se.helper` / `OneXraySEmacOSHelper`。
helper 继承沙盒，代理方式不安装或激活 NE/SE。切换前仅查找本 App 已有 VPN profile，取消其 on-demand 并等待停止，不触碰其他 VPN。
Windows EXE/MSIX 与 Linux 代理使用自身普通用户 Core 子进程及 `-set-dns=false`，不走旧提权、Vole/TUN、网卡或 capabilities 检查；已有安装包的 Core file capabilities 保留。

自动系统代理仅在 Windows 当前用户策略允许、或 GNOME 所需 schema/session/逐键写权限可用时启用；macOS、KDE 和其他环境提供手动端点。
Core 与本地入口就绪后，先保存本设备私有恢复记录，再写入并读回系统设置；真实接管状态与保存偏好分开显示。
恢复记录读写共用 65,536 字节上限；以实际 UTF-8 编码大小判定，超限时在触碰临时文件或系统代理设置前拒绝。
停止/失败/异常退出先条件还原仍归本次持有的设置，再释放 Core。外部修改保留；若仍指向本端点但无法安全还原，报告失败并保留可重试的运行及端点。
已知代理会话的显式断开、退出与确认重连不因锁存的状态查询错误失去清理重试机会；仍须实际还原并确认停止后才能重连或保存。
自动模式只读观察系统代理设置变化，不把 metrics 不可用或外部改代理当作 Core 已停止。
崩溃/掉电后的记录在下次同用户启动时恢复，不能承诺即时清理；手动填写的系统/浏览器代理不由 App 自动还原。

以下隧道 DNS 与原生平台选项适用于 TUN；代理保留相应草稿供切回时使用。

TUN 地址只读，隧道 IPv4/IPv6 DNS 与 Apple DoT 域名可编辑，独立于路由 DNS，保存在平台策略 JSON。
原生 DNS 必须是对应地址族 IP；DoT 域名不是搜索域，需与服务器证书匹配。
有效设置变化按已连接确认重连；停用的域名/IPv6 设置保留，不因其变化重连。
Windows Wintun 与 Linux 的托管 TUN 入站显式设置 `autoOutboundsInterface: "auto"`。新建出站连接跟随 Xray 更新后的物理出口。v26.11.9 的 Wintun 在 Wi-Fi 和以太网均有可用默认路由时优先 Wi-Fi，Linux 优先选择 IPv4 默认路由，再在同一地址族内按 metric 选卡。编译运行配置时清除出站和独立下载流中的固定接口名，已有 TCP 连接仍由原连接的生命周期管理。
Linux 的进程 DNS 使用同一组 Xray socket 控制器。Windows EXE 使用 `-set-dns=false`，由 Wintun 管理进程解析器。

Windows MSIX 使用私有 SOCKS 和 Vole UWP 系统隧道。每次会话启动时，OneXrayCore 分别为 IPv4 和 IPv6 选择路由与接口合计 metric 最低的可用默认路由。候选网卡包括活动的以太网、Wi-Fi、移动宽带硬件，以及 Hyper-V 登记的宿主机以太网端口。Core 按地址族绑定出站和进程 DNS，系统保存的 Core 启动参数仅包含 DNS 和配置等运行信息。
MSIX 的 Flutter 主进程在前台和托盘订阅 Windows 的 IPv4/IPv6 路由、IP 接口和单播地址变化。首个通知开启 200 毫秒合并窗口，到期读取包含两个地址族出口的指纹。任一地址族的出口变化时，300 毫秒后主动复查。两次读到同一新指纹后，连接协调器在执行前重新核对会话和系统 VPN 状态。用户在 Windows 设置中断开仍有物理出口的 VPN，正在确认或排队的换网请求都会失效。

若 Flutter 观察到所有物理出口消失，且原 VPN 已断开，恢复后的出口连续两次读数一致时，App 会重新启动原配置。同一网卡恢复也适用。若 VPN 在出口恢复时仍保持连接，这次断网记录随即失效。应用内主动停止或会话更换也会撤销待执行的重连。

Flutter 同时订阅 Windows System 日志中的电源睡眠/新型待机事件（`Microsoft-Windows-Kernel-Power` `42`、`107`、`506`、`507` 与 `Microsoft-Windows-Power-Troubleshooter` `1`），直接读取事件 ID 与内核时间戳。系统进入睡眠或新型待机期间，已连接会话保留恢复基线且不在睡眠中发起重连；即使物理路由始终保持在线（如 Modern Standby S0 网络连接状态），或 `RasClient` 断开事件先于/晚于睡眠记录到达（按 5 秒宽限窗口结合内核时间戳与当前时间关联，并覆盖唤醒后 5 秒内的迟到断开），唤醒后只要原会话已断开且物理出口连续两次读数稳定一致（唤醒恢复确认间隔为 1 秒），App 即通过连接协调器重新启动原配置。若 VPN 在唤醒后仍保持连接、或用户在睡眠前超过宽限窗口已在 Windows 设置中断开、或应用内主动停止/切换会话，则不重连。

主动断开、维护停机或启动新连接时，若停止旧 VPN 失败，App 会核对系统状态与保存的会话。停止前的状态查询失败也会触发复查。确认原会话仍在线后，App 用停止前的出口指纹检查命令期间的换网。已撤销的重连请求保持失效。若用户再次取消，前一次失败的停止操作无法恢复监听。

Flutter 订阅 Windows Application 日志中与当前 profile 名匹配的 RasClient 拨号、连接成功、失败和终止事件。订阅就绪、收到事件或回到前台时，Flutter 向 Vole 读取该包的系统 VPN 状态与快照 token。收到状态或唤醒通知后还会在 300 毫秒后复查一次，覆盖日志先于 WinRT 状态更新的情况。状态和物理出口稳定时没有周期性查询。状态、电源或出口任一订阅失败均在 10 秒后重试注册，回到前台时也会重试。VPN 状态或快照变化时会重新检查物理出口。

Flutter 完全退出后由 Windows 管理 VPN 生命周期，系统下次启动该配置时 Core 会重新选卡。升级前已保存的系统 VPN 配置若包含旧版网卡参数，从 OneXray 连接一次即可重新发布，之后可直接从 Windows 设置连接。App 发现仍在运行的旧版固定网卡会话时也会重新发布。

iOS/iPadOS 切换网络时，系统不向旧接口上的 socket 报错，Core 会继续复用这些出站连接，直到自身超时。NE 在运行配置根 `env` 中写入 `libxray.conntrack`，libXray 在启动时以记录 TCP 连接的拨号器替换 Core 的进程级系统拨号器。NE 在启动 Core 前开始用 NWPathMonitor 观察扩展自身不经隧道的默认路径，首个结果作为 Core 所用网络的基线，启动期间的变化在 Core 运行后再判断。指纹由首个物理接口（Wi-Fi、蜂窝或有线）的类型与名称、IPv4 地址和 IPv4 网关组成；仅当接口除 464XLAT 的 192.0.0.0/29 外没有 IPv4 时，再加入全局 IPv6 地址的 /64 前缀。DNS、utun 和同一前缀内的 IPv6 隐私地址变化不计入。最后一次变化后 1.5 秒内没有新变化时（同一轮变化最长等待 8 秒），NE 重新读取当前路径；指纹与基线不同，则在 Core 队列上调用 libXray 的 `resetConnections`。它以 `SO_LINGER` 0 关闭 Core 经系统拨号器建立的出站 TCP 连接，取消正在进行的 TCP 拨号并重试一次；XHTTP、gRPC 等传输随后在当前网络上重新拨号。重置时比较的较早路径是上次重置（或启动）时的路径和推迟期间稳定过的路径，不含与当前路径相同者；变化稳定前短暂出现的中间路径不计入。这些路径都不在当前接口上、与当前路径也没有共同 IPv4 地址时，保留本地地址属于当前接口的连接，即 Core 在当前网络上建立的连接；否则（如同一接口上的变化，或共有 464XLAT 地址）关闭全部连接。回环连接和 UDP socket 不会被关闭。Core、DNS 缓存、隧道 FD 和系统 VPN 状态保持不变；经被关闭连接承载的代理和直连流会中断，应用随后重新连接。路径在变化稳定前回到原网络、离线后直接回到原网络，或暂时没有可用物理接口时，不重置；已在其他网络上重置后再回到原网络会再次重置。两次重置至少间隔 5 秒，计时包括设备休眠时间；过早的重置推迟而不丢弃，到期时若仍有一轮变化未稳定则等它结束，再按当时的路径重新判断。推迟期间路径若在其他网络上稳定过，Core 可能已在该网络上建立连接，因此即使之后已回到原网络也照常重置；这时较早路径只剩这些网络，原网络上的连接可按上述规则保留。重置失败（例如所用 libXray 不支持该方法）时，行为与未启用时相同；仅 Debug 构建记录 libXray 的返回。Core 启动失败、停止隧道或新的启动会使观察和待执行的重置失效。macOS 的 NE 与 System Extension 使用同一机制。

Mac 从睡眠唤醒时，网络即使未变，睡眠前建立的连接也可能停滞：Mac 睡眠时收不到数据（使用电池时还会断开 Wi-Fi，接通电源时 Wi-Fi 保持关联），对端在此期间发出的数据得不到确认，要等退避后的重传定时器到期才继续发送。这期间连接仍会确认 Core 发出的数据，Core 却可在唤醒后数十秒内收不到任何数据，系统也不报错。NE 以计入睡眠与不计入睡眠的两个时钟之差得出睡眠时长，在系统通知唤醒时判断，路径回调和每 2 秒运行时间一次的检查也会判断；接通电源时唤醒后没有路径变化，只有后者不依赖系统通知。睡眠达到 10 秒时，NE 在发现睡眠的当下立即关闭全部出站 TCP 连接，不等物理路径可用，也不经稳定等待：此刻存在的连接都建立于睡眠之前，而稍后再重置会连同 Core 在唤醒后新建的连接一并关闭。重置时读到的路径成为新的基线；它若在 1.5 秒内被替换（例如唤醒后链路随即断开），则视为从未承载连接，之后稳定下来的路径直接作为基线，即使换了网络也不再重置。该路径持续超过 1.5 秒后再发生的变化，按上述换网规则处理。更短的睡眠不重置，对端的重传会在与睡眠时长相近的时间内到达。每次睡眠至多重置一次。Core 尚未运行，或距上次重置不足 5 秒时，不立即重置，改为待有可用物理路径并经过 1.5 秒稳定等待后重置，此时较早路径包含当前路径，网络未变时关闭全部连接。首个路径回调之前的唤醒不处理。iOS/iPadOS 不按唤醒重置。

EXE 默认 `autoSystemWfpBlockLeak: ["dns"]`，Raw/提供方显式列表保留，`[]` 可关闭该项；不启用 `misconfigtun`。
Core v26.10.31 起，`dns` 包含 UDP/TCP 53、Windows DNS Client、TCP/UDP 853（DoT/DoQ）；
也可用 `windnsclient`、`tcp/<端口>`、`udp/<端口>` 细分选择，端口合法性与平台前置条件由 Core 检查。
WFP 阻断绕过 TUN 的连接，不改变路由；局域网 DoT/DoQ resolver 若经更具体的 LAN 路由直达，可能被阻断。
已有的 tunIn 853 代理规则只处理实际进入 TUN 的流量，不保证这些旁路请求自动转入 TUN。
需要旧范围的 Raw 可显式使用 `["udp/53", "tcp/53", "windnsclient"]`；App 不自动迁移用户列表，
也不承诺阻断所有 DoH。MSIX 使用 Vole，不应用这套 Xray 原生 TUN/WFP 设置。
Linux 不默认接管系统 DNS；Raw 的 autoSystemDnsToGateway 依赖可工作的 systemd-resolved/resolvectl、
独立 Core DNS 及相应 DNS 出站规则，App 不探测发行版或失败回退。
强杀后系统 DNS 可能需手动恢复；这些 Core 平台能力不在 Dart 重复实现。

### Apple 路由与 VPN 图标

排除网段仅在关闭 includeAllNetworks 时传入 NE excludedRoutes，默认空，不自动加私网或修改 Xray/DNS。
开启全流量时保留但不校验/应用停用列表，其变化不重连；关闭 IPv6 同样不传对应路由。
保存只检查原生 CIDR/网络地址要求，不沿用 Windows 限制，不提供企业 Split DNS。
iOS/iPadOS 隐藏图标默认关闭，仅非全流量时生效：运行副本追加 0.0.0.0/31，IPv6 开启另加 ::/127。
不写回用户列表，不改变状态来源；依赖系统路由行为，可能影响网络切换，不保证所有系统版本隐藏。

### APNs 预设

iOS/iPadOS 16.4+ 可在系统 VPN 上应用「APNs 走代理」。智能路由、常规自定义及全部通过 VPN 支持此预设；
连接准备按实际解析目标判断适用性，专家 Raw、高级自定义和提供方完整图不应用。预设默认关闭，手动偏好仍独立保存。
生效时由同一启动请求启用全量接管与 IPv6、关闭 APNs 绕过，并在智能路由和常规自定义的运行图优先代理
`push.apple.com` 与 Apple 公布的 APNs 双栈网段。流量匹配限定设备隧道，域名使用既有的代理 DNS 解析器。
其它路由与代理链继续使用用户配置；全部通过 VPN 复用当前的代理路径。

变更使用原有确认重连与保存流程。Widget、控制中心和系统按需对待应用的启动快照使用
[原生启动保护](external-interfaces.md#ios-widget-动作与链接)。

### IPv6 策略

关闭时 Apple/Android/Linux/EXE 不配置隧道 IPv6 地址、路由和 DNS；MSIX/Vole 保留自身处理。
DNS 查询关闭时设为 UseIPv4，开启 UseIP；普通按 server，Raw 同时根级和对象 server。
全局服务器拨号的显式非系统策略在关闭 IPv6 时按 UseIPv4 生效，Happy Eyeballs 停用，保存的策略与开关不变；
系统默认仍保留原 AsIs 路径，不因关闭 IPv6 额外强制 Core 解析。
不额外屏蔽 IPv6 流量、不加 ForceIPv4/hosts，也不拒绝 IPv6 字面节点；Raw 用户其他 IPv6 字段保留。

## JSON 编辑辅助

节点、高级模板与 Raw 共用 re_editor、本地诊断和轻量补全，常规路由继续表单。
语法错误按原文 UTF-16 offset 给出行列；App 结构错误可给明确字段路径，歧义不强行定位。
libXray 原始原因完整可复制，不猜字段，不把投影行号当原文位置。
改文本清除旧错误，光标移动不清除；迟到结果不标记新草稿，保存期间的新编辑保留并提示未保存。
停顿只查本地语法，显式保存才走既有验证/依赖流程，不自动重连或修复用户 JSON。
补全按类型/位置过滤常用字段、枚举、tag 和安装的 Geodata，不作白名单、不猜凭据。
保留引用与撤销历史，组字/非折叠选区不补全；候选支持点击与键盘，内容 LTR、文案跟随语言。
文件/剪贴板错误完整展示，仅原 JSON 语法错误提供原文位置，不把链接/下载失败伪装成编辑位置。
提示按字段所在模块区分 DNS 查询、路由匹配与拨号策略，支持 Core 的地址族优先次序、Force 策略和 Happy Eyeballs 对象；
DNS 查询不提示拨号的地址族顺序，保留 UseSystem。XDNS、MASQUE WARP、TLS 和 DNS/嗅探仍按原生结构提示。
高级模板只提示其可保存的策略/探测字段，不提示运行 selector/fallback/subjectSelector；Raw 保留完整模块提示。
MASQUE/XDrive/XHTTP 的 XMUX 与 VLESS/VMess 的 `multiplex` 各自按路径提示；XDNS resolver 的 TLS/QUIC 与普通 TLS/ECH 复用对应模块提示，限定各自归属。
XDrive template 提示限定在节点/Raw 的原生传输对象，覆盖认证、操作和重试；`hrefPath/hrefMethod` 只提示在操作对象。
HTTP 方法仅给常用候选，headers/form、URL、JSON 路径、模板变量和未知字段保持自由编辑，保存及分享不投影嵌套 Map。
XDrive S3/DB 字段只在对应传输对象提示，`s3` 提示 `region`/`prefix`，`db` 提示连接池/预取/前缀等键而不插入字符串形式的布尔值，secrets 不生成凭据候选。
FinalMask 的 TCP Fragment 与 UDP mask 分别按实际路径提示；高级模板只在 Freedom 辅助出站开放相关提示，旧 Freedom 字段仍可编辑。
sockopt 提示包含 tcpKeepAliveIdle/tcpKeepAliveInterval 与 tcpMptcp。
Freedom `firewall`（及兼容旧 `finalRules`）提示 `action`、`network`、`port` 和 `ip`，阻断规则还提示 `delay`、`logLevel` 和 `reply`。
Core 继续接受阻断规则中已有的 `blockDelay`，并在两个字段都存在时使用该旧值。IP Geodata 候选仅进入对应 `ip` 字段。
Core v26.10.31 默认关闭系统 TCP listener 的 MPTCP，App 托管 LAN 入站沿用此默认值；
Raw/提供方显式 `tcpMptcp` 布尔值继续保留，不向运行配置统一注入 false，也不改变出站拨号策略。
Raw TUN 的 WFP 值提示包含 DNS Client、`all`、`allexceptlan`、`tcp`、`udp`、`icmp` 和端口及地址范围示例。
自由输入可使用 Core 支持的其它端口、端口范围及 IPv4/IPv6 CIDR，候选仅供编辑时参考。
XHTTP 的 `xhttpSettings` 与兼容别名 `splithttpSettings` 在真实传输对象及 `extra` 下提示 `uplinkHTTPMethod`，
提供 POST/PUT/OPTIONS/GET 常用候选，其它方法仍可输入，GET 的 `packet-up` 模式约束由 Core 检查。默认仍为 POST；
OPTIONS 上行修复需要远端服务端升级，单独更新客户端不能修复旧服务端。
存在 `extra` 时，Core 以其替换配置主体，只从外层继承 host/path/mode；App 保留原图，不合并或搬移内外字段。
`h2Params` 在 XHTTP 入站、出站及其 `extra` 中提示键，用于客户端与服务端 HTTP/2 调优。
其内部 JSON、未知子字段保持自由编辑，不维护 Go HTTP2Config 子结构字典；参数在 HTTP/2 拨号或监听启动时解析，
`testXray` 构造成功不代表 HTTP/2 参数已启动或生效。
除 `noise.script` 键提示外，Lua 脚本内容本身不属于 JSON 编辑提示、普通模型或资源管理范围。

## 运行协调与统计

`ConnectionCoordinator` 串行停止并确认旧运行，再准备/启动/确认新运行，最后提交设置。
TUN 启动请求使用 `run/start.json`，桌面代理快照使用 `run/proxy-start.json`；各自的 coreInvokeText 为实际输入，metadataJson 仅还原运行描述、运行引用和起始时间。
状态检查与停止以实际活跃的 backend 为准，并从对应文件恢复身份；保存偏好或另一模式的旧快照不能冒充正在运行的会话。
显式停止须分别确认两个受管 backend 均已断开，覆盖从系统设置额外启动保留 VPN 的情况；任一端停止失败仍保留重试机会。
macOS 上即使 TUN 已断开，仍须执行原生停止以禁用按需重连。
旧 metadata 缺 profile 或节点 sourceId 仍能恢复；提供方 profile 字段与 nodeIds/sourceIds 标识运行中的配置与来源，不因 entries 为空而丢失身份。
不另存 App 计划、快照或跨进程提交日志。文件队列在连接命令取得执行权后进入；只读状态/metrics 不入队。
停止失败不继续准备；启停已开始后的失败尽力停止本次运行并进入 failed，不恢复旧连接/输入。
不能确认停止时仍以原生状态为准，缺少 metrics 或描述不等于断开。

每次实际启动新的 Core 前，运行拥有者在旧 Core 已停止、输入准备完成后清空固定 `run/access.log` 和 `run/error.log`，
日志关闭时也处理旧文件；文件不存在可继续，目录或符号链接占位及删除失败会阻止本次启动。
代理进程使用与编译配置相同的原生数据根目录，MSIX 对应包内数据目录；系统代理恢复记录仍单独保存在本机应用支持目录。
只处理这两个托管日志，不清理节点、路由、运行请求、Geodata、用户导出或启动诊断 `.error`。
普通 Apple NE、SE 扩展容器、模拟器、Android 原生 saved-start 和桌面 App 启动分别在实际 Core 启动入口处理；
MSIX 先停止系统会话并确认旧 Core 进程退出，外部宿主自主恢复仍由宿主负责。
预览、保存、校验、状态刷新和已运行时重复启动不清日志；开始本轮后失败保留本轮日志供诊断。
启用错误日志时，Apple 与 Android 实际 Core 启动失败会将有界诊断追加写入受管 `run/error.log`（校验非符号链接与普通文件，并限制单条与累计大小），Apple 隧道通过可跨 XPC 安全序列化的 `NSError` 保留启动错误详情。
清理发生在下一轮启动，单次持续运行期间不进行大小或年龄轮换。
Apple 隧道扩展在后台串行队列内检查 Core 状态、复核启动代次、清日志并启动；停止先使旧代次失效再排队关闭 Core，
迟到的准备、启动结果和 SE 等待超时不清日志、不重启已停止的隧道，也不覆盖新一代状态。

桌面启动前在旧 Core 停止后清理 core-inputs，生成本次唯一输入和 error 文件，通过 -error-file 获取加载/构造/启动原因，
无诊断才用通用错误，不再运行 testXray。发布需包含支持该参数的 Core。
MSIX snapshotToken 只验证 Vole 宿主会话，不是可删的 App 快照。
EXE/Linux 按精确 Core 进程名管理全部匹配实例，不保存 PID/路径归属记录；停止可影响其他安装的同名 Core。
只有确认全部退出才断开，查询/提权/监测失败不伪装空闲；过期查询不更新状态。
Geodata 始终使用唯一平铺 datDir，启动不复制文件；SE 跨容器传输见 [数据管理](data-management.md)。

### 状态同步

先订阅再读原生状态，必要授权见 [App 启动](app.md#平台前置条件与权限)；回前台/可见或重新获焦时校准。
业务层无统一状态轮询或启停缓存，操作前查询平台；UI 状态只展示。
Apple 使用 NE 状态通知，Android 使用资源查询/生命周期广播/进程退出通知；EXE 用进程句柄退出，
Linux 用自身 exitCode 或接管 pidfd（不支持时报错，不降级轮询）。
MSIX 在前台和托盘均由系统通知触发状态读取。应用内启停命令在返回前做有超时的快速确认。
startVpn/stopVpn 成功返回已确认状态，不仅是“提交命令”；只读返回不通过回调绕行，运行描述来自已确认 backend 的对应启动快照。

Android 每次原生启动使用内部单调 request ID，启动 Intent、Binder 查询和状态广播携带相同身份，
不关联订阅或配置记录。App 在交付启动前绑定本次身份，旧运行迟到的成功、断开和错误广播不完成或拒绝新命令。
启动中的广播只用于建立 Binder 退出订阅，Core 成功后才确认已连接；本次启动失败、取消或进程退出仍及时失败。
Widget/Tile 与 saved-start 使用同一身份合同，无 App 待处理命令时也能同步其新运行。

### 启动后节点参考探测

确认已连接后，协调器异步安排一次参考探测，不占用启停命令队列，也不影响连接完成。
协调器在实际发出探测时，将原生会话标识记入本机运行目录。短暂恢复、返回前台或重开 App 接管原隧道时复用这条记录。即使原样复用保存的节点和配置，真正新建的连接也会重新探测一次。尚未执行的延时探测可以在恢复后补做，旧会话迟到的结果直接丢弃。
Apple 系统隧道使用系统连接时间，Android 使用本次设备启动和 VPN 服务启动请求的标识，Windows 和 Linux 隧道使用 Core 进程身份，桌面本地代理在每次启动时生成独立标识。原生身份暂不可用时等待状态确认。后台入口建立的隧道可在 App 首次接管时补测。

探测复用 `PingBatchRunner` 和 libXray 临时 Core，读取现有测速 URL 与 timeout；
直接使用本次编译图中的完整代理链，保留最终出口、拨号代理及辅助依赖，不修改实际运行 JSON 或新增 HTTP 入口。
适用于 App 管理的全部使用 VPN、智能、常规自定义及高级自定义路由；
Raw、提供方完整配置、无法明确辨识代理链的图及 iOS 模拟器跳过，不擅自选择 direct、block 或 DNS 出站。

任一适用链路成功即静默，全部失败仅通知 UI 显示一次弱 toast；跳过不产生失败提醒。
结果不写入节点延迟或显示/选择排序，不停止、重连或将 VPN 标为失败，也不替代手动测速与运行中的最低延迟观察。
临时 Core 的请求仍可能受当前 VPN 和系统路由影响；结果只供判断参考 URL 可达性，不能据此认定当前隧道健康、实际会话出口或服务解锁情况。

### 本次流量

可见连接页且已连接时共享一个秒级 metrics 采样器；resumed/inactive 均可见，失焦不重置基线。
无可见连接页、隐藏/后台或断开停止；重新显示建立新速率基线。仅重建流量区域，高级时长用独立本地时钟。
GET /debug/vars 仅统计 stats.inbound 的 `tunIn` 本次上下行，局域网共享及其它入站均不计入；
相邻有效样本算速率，未创建计数按零。Android 通知/Widget 使用相同范围。
失败保留内存计数、速率不可用，恢复重建基线。断开清空，无累计持久化/清零/独立 libXray 统计服务。
运行描述定位 metrics 端口，不以读取成功判断连接状态。

Android OneVpnService 独立秒级采样供通知/Widget，亮屏运行、熄屏暂停清速率，失败不重连。
不使用额外前台服务/WorkManager/闹钟；正常停止、撤权、销毁取消，强杀不保证即时 Widget 刷新。
Provider 与 VPN 同处 :native，流量只在内存传递，不写文件/Preferences。仅 localhost 开放 metrics 明文例外。
Widget 使用系统语言/主题、4×2 紧凑布局；语言/尺寸变化只刷新展示，不启动采样。

Widget/Tile 共享原生 saved-start：完整 start.json 且权限就绪则直接启动 VPNService，不打开 Flutter。
缺输入/权限才复用 App 启动入口；不重复预检或下载，重复启动按服务自身资源处理。
复用最后生成的配置/端口/节点，不读库重选或测速，更新会话时间并重新创建 TUN/fd；失败通知，不自动重试。
关闭直接原生停止，数据区只打开 App。广播自动化复用此入口但有独立授权及清理阻断，见 [外部接口](external-interfaces.md)。
