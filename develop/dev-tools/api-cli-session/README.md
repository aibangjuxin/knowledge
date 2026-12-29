# api-cli-session — 会话型 API 的命令行客户端

> 面向这类 API：**有 Swagger / OpenAPI 文档，但后端只支持「浏览器页面登录」**，
> 登录后靠 Session Cookie 维持会话，脚本化调用时需要自己处理登录与 CSRF。

## 目录

| 文件 | 说明 |
|---|---|
| [`session-auth-api-cli-best-practices.md`](session-auth-api-cli-best-practices.md) | **主文档**：业界最佳实践总览（契约优先 → Cookie Jar → CSRF → 客户端选型 → 排错 → 安全红线） |
| `api-cli-session.sh` | 参考实现：会话型 API 的命令行客户端（`login` / `get` / `post` / `status` / `logout` / `raw`） |
| `mock-api.py` | 本地假服务端（表单登录 + CSRF + Session Cookie），用于端到端自测 |

## 30 秒速览

```bash
# 1) 先看契约里有没有机器鉴权（有就别模拟浏览器了）
curl -sS https://api.example.com/openapi.json | jq '.components.securitySchemes'

# 2) 只有会话登录时: 一次登录, 之后复用同一份 cookie jar
export BASE_URL=https://api.example.com API_USER=me@example.com
./api-cli-session.sh login                                   # 交互输入密码
./api-cli-session.sh get  /api/v1/orders
./api-cli-session.sh post /api/v1/orders '{"item":"widget"}'
```

要点两条：**`curl -c/-b` 同一份 cookie jar** 维持会话；**CSRF 双提交 token** 处理正确。
细节见[主文档](session-auth-api-cli-best-practices.md)。

## 本地自测

```bash
python3 mock-api.py &                          # 假服务端 127.0.0.1:8765 (demo/s3cret)
export BASE_URL=http://127.0.0.1:8765 API_USER=demo API_PASS=s3cret
./api-cli-session.sh login && ./api-cli-session.sh get /api/orders
```

> cookie jar 默认落在 `${XDG_CACHE_HOME:-$HOME/.cache}/api-cli-session/cookies.txt`（权限 600），
> **不要提交进仓库**。
