<!-- keywords: 登录, 令牌, api token, cloudflare, 网址, 地址, 账户, http, https, 服务令牌, 退出登录, oidc, 通行密钥, passkey, 身份提供者, pocketid, keycloak, authentik -->

# 连接你的服务器

你需要两样东西：在浏览器中打开 OpenTodo 时使用的地址，以及从 OpenTodo 网页版获取的 API 令牌。

如果你使用端到端加密，请在登录前阅读 [哪些数据会离开你的设备](privacy.md)。处理加密文本请使用 OpenTodo 网页版。

## 创建令牌

1. 在浏览器中打开 OpenTodo。
2. 前往 *Settings › Integrations › API tokens*。
3. 创建一个具有 *Full access* 权限的令牌并拷贝它。只读令牌无法存储你的更改。

## 登录

1. 在 Dayline 中选择 **连接服务器**。
2. 输入 **服务器地址**，例如 `opentodo.example.com`，然后选择 **继续**。
3. 将令牌粘贴到 **API 令牌** 下，然后选择 **登录**。

> [!IMPORTANT]
> Dayline 仅在本地网络中支持 `http://`。HTTP 会以未加密的方式发送你的令牌和任务。请尽可能使用 HTTPS。使用 HTTP 时，请在令牌屏幕上核对地址，并且只在可信的网络中允许连接。如果你返回地址屏幕，Dayline 会再次询问。

随后 Dayline 会将你的任务副本载入此设备。请在每台 iPhone、iPad 或 Mac 上重复这些步骤。Apple Watch 使用你 iPhone 上的账户。

## 如果你的服务器受 Cloudflare Access 保护

Dayline 会发现这层保护，并询问你如何通过。**在浏览器中继续** 会在浏览器中打开登录页面。它支持你的服务器的所有登录方式，例如 Google、GitHub、通行密钥，或 PocketID、Authentik、Keycloak 等你自己的身份提供者。**使用电子邮件验证码登录** 会在 App 内打开登录页面，通过电子邮件获取一次性 PIN 码。如果服务器所有者给了你服务令牌，请选择 **使用服务令牌**。之后你仍然需要 OpenTodo 令牌。

## 退出登录

在 **设置** › **账户与服务器** 中选择 **退出登录…**。你的任务会保留在服务器上，此设备上的副本会被删除。如果还有更改尚未发送，Dayline 会先提醒你。

登录失败？请参阅 [解决登录问题](fix-sign-in.md)。
