<!-- keywords: 登入, 權杖, api token, cloudflare, 網址, 位址, 帳號, http, https, 服務權杖, 登出, oidc, 通行密鑰, passkey, 身分識別提供者, pocketid, keycloak, authentik -->

# 連接你的伺服器

你需要兩樣東西：在瀏覽器中打開 OpenTodo 時使用的位址，以及從 OpenTodo 網頁版取得的 API 權杖。

如果你使用端對端加密，請在登入前閱讀 [哪些資料會離開你的裝置](privacy.md)。處理加密文字請使用 OpenTodo 網頁版。

## 製作權杖

1. 在瀏覽器中打開 OpenTodo。
2. 前往 *Settings › Integrations › API tokens*。
3. 製作一個具有 *Full access* 權限的權杖並拷貝它。唯讀權杖無法儲存你的更改。

## 登入

1. 在 Dayline 中選擇 **連接伺服器**。
2. 輸入 **伺服器位址**，例如 `opentodo.example.com`，然後選擇 **繼續**。
3. 將權杖貼到 **API 權杖** 下，然後選擇 **登入**。

> [!IMPORTANT]
> Dayline 只在區域網路中支援 `http://`。HTTP 會以未加密的方式傳送你的權杖和任務。請盡可能使用 HTTPS。使用 HTTP 時，請在權杖畫面上核對位址，並且只在可信任的網路中允許連線。如果你返回位址畫面，Dayline 會再次詢問。

接著 Dayline 會將你的任務副本載入此裝置。請在每部 iPhone、iPad 或 Mac 上重複這些步驟。Apple Watch 使用你 iPhone 上的帳號。

## 如果你的伺服器受 Cloudflare Access 保護

Dayline 會察覺這層保護，並詢問你要如何通過。**在瀏覽器中繼續** 會在瀏覽器中打開登入頁面。它支援你伺服器的所有登入方式，例如 Google、GitHub、通行密鑰，或 PocketID、Authentik、Keycloak 等你自己的身分識別提供者。**使用電子郵件代碼登入** 會在 App 內打開登入頁面，透過電子郵件取得一次性 PIN 碼。如果伺服器擁有者給了你服務權杖，請選擇 **使用服務權杖**。之後你仍然需要 OpenTodo 權杖。

## 登出

在 **設定** › **帳號與伺服器** 中選擇 **登出⋯**。你的任務會保留在伺服器上，此裝置上的副本會被刪除。如果還有更改尚未傳送，Dayline 會先提醒你。

登入失敗？請參閱 [解決登入問題](fix-sign-in.md)。
