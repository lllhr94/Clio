# Clio 的 ChatGPT 登录原型

基线为 `batch-0.38` 的 `2341e14d81be090212ac6f3c62603dc7834a8a2e`。独立工程和 Clio Debug 启动参数 `-clioChatGPTOAuth` 使用同一页面。独立工程无需 Clio 主工程的斗室资源、扩展或服务商密钥。两个 App 的钥匙串各自独立。这个单账号原型仅保留一个注册映射。

## iPhone 验收

1. 在装有 Xcode 26 和 XcodeGen 的 Mac 进入本目录，运行 `xcodegen generate`，打开 `ClioOAuth.xcodeproj`。在 ClioOAuth target 选择自己的 Personal Team 和可用的唯一 Bundle Identifier，选 iOS 26 或更新的 iPhone，开启开发者模式并运行。也可用已有 Clio Debug 构建流程加上述启动参数。
2. 点「测试本机 Safari 回调」。系统 Safari 视图应自动关闭，页面显示「本机 Safari 回调成功」。这只验证 iPhone 上的浏览器、本机监听和返回页面。遇到空白页或超时，记录 iOS 版本和可见错误，在这里停下。
3. 点「使用 ChatGPT 登录」，确认地址属于 auth.openai.com，先关闭 Safari 验证取消，再重新点入并自行完成登录。应回到原页面，只显示已登录。点「授权使用 ChatGPT 套餐」，在官方页面明确同意，保持 credits 关闭。拒绝时仍应保留登录状态。若账号在 ChatGPT 设置里曾允许此应用使用 credits，请先关闭，以确保本次只测套餐。
4. 点「获取可用模型」，选一个模型，点「发送一次」。观察文字增量及最终「回复完成」。在 ChatGPT 设置 → Usage 核对本应用用量和额度设置。失败时只记状态、错误码和请求 ID。请勿复制回调 URL、授权码或令牌。重启后检查登录仍在。点「断开连接」后重新启动，确认需重新登录。
5. 对完整 Clio，移除启动参数，检查原聊天、附件选择和 Provider 设置可正常打开。

## 可复现的自动化检查

在仓库根运行：

```sh
swiftc -D CLIO_OAUTH_STANDALONE Spikes/ChatGPTOAuth/Sources/Contract.swift Spikes/ChatGPTOAuth/Tests/main.swift -o /tmp/clio-contract
/tmp/clio-contract
python3 Spikes/ChatGPTOAuth/Tests/test-flow.py
python3 tools/test_chat_flow.py
```

在 Mac 的本目录执行 `xcodegen generate`，运行 ClioOAuth scheme 的 Test。UI 测试点击同一个无账号探针按钮，断言 Safari 回到开发页。远端身份、套餐可用性和额度归属须由用户本人操作核实。

## 回调和预览契约

使用 Apple 的 SFSafariViewController 独立显示网页，Clio 保持前台。监听器先绑定 IPv4 回环随机端口，在 ready 后才打开浏览器。仅接收匹配 Host、端口和路径的请求，再验证单次 state 和 issued client ID。Safari 的关闭、超时和完成都会释放监听器。没有申请关联域名或增加 URL scheme。苹果的组件说明和 OpenAI 的回调要求并未构成对二者在这台 iPhone 上端到端可用的保证。

初次注册仅请求身份 scopes。套餐按钮才发起第二次授权；同时检查实际授予的 direct scope。令牌换取绑定 PKCE、同一 redirect_uri 和 resource。ID token 使用官方 JWKS 校验 RS256 签名、issuer、audience、exp 和 nonce，复登核对 subject。设备专用钥匙串保存 host、注册映射及凭据。断开后保留映射，若撤销失败会提示去 ChatGPT 设置检查。

模型选择遵循账号目录的顺序、visibility、display_name 和 slug。Responses 仅发一次文本请求，store=false、stream=true，只有 response.completed 才成功。用量限制和中断后不会重发。额度与 credits 设置由官方账户管理。

[OpenAI 注册与回调](https://developers.openai.com/siwc/token-sharing-open-source/sign-in) · [模型与推理](https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference) · [预览限制](https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations) · [会话管理](https://developers.openai.com/siwc/token-sharing-open-source/profiles-and-sessions) · [Apple Safari 视图](https://developer.apple.com/documentation/safariservices/sfsafariviewcontroller)
