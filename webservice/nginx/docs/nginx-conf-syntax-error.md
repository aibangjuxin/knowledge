# Nginx 配置语法错误速查（emerg invalid number of arguments 等）

> 面向场景：Nginx 引擎启动即失败，日志里出现
> `nginx: [emerg] invalid number of arguments in "add_header" directive in /etc/nginx/conf.d/example-api.conf:17`

## 1. 报错怎么读

```
nginx: [emerg] <具体描述> in <配置文件>:<行号>
```

| 片段 | 含义 |
|:---|:---|
| `[emerg]` | **配置解析阶段的致命错误**，Nginx 在启动 / reload 前就中止，不会带病运行 |
| `in "<文件>:<行号>"` | 直接告诉你去哪个文件的哪一行改，不要全局搜 |
| `invalid number of arguments` | **指令参数个数不对**（不是"值写错"，也不是"权限问题"） |

> **影响面**：这类错误发生在 Nginx 进程起来之前 →
> - 裸机 / VM：服务直接起不来
> - 容器：容器立刻退出，K8s 里表现为 `CrashLoopBackOff`
> - 存量流量：一般发生在变更后，reload 失败则旧进程继续服务（配置不生效），若直接重启则整段不可用

## 2. 本例根因：`add_header` 参数个数不对

### 2.1 正确语法

```nginx
add_header <名称> <值> [always];
```

- 必须给 **2 个** 参数（名称 + 值），可选第 3 个 `always`（需要 **Nginx ≥ 1.7.5**）
- 源码层面对应 `NGX_CONF_TAKE23`：**只能 2 个或 3 个**，少一个或多一个都报同一条错
- 一次指令只能加 **一个** header；要加多个就写多条 `add_header`

### 2.2 常见踩坑对照表

| 错误写法 | 报错原因 | 正确写法 |
|:---|:---|:---|
| `add_header X-Frame-Options;` | 只有 1 个参数，缺 value | `add_header X-Frame-Options SAMEORIGIN;` |
| `add_header X-Frame-Options SAMEORIGIN always extra;` | 4 个参数，多余 | `add_header X-Frame-Options SAMEORIGIN always;` |
| `add_header Strict-Transport-Security max-age=63072000 includeSubDomains preload;` | **value 含空格但没加引号**，被拆成 4 个参数 | `add_header Strict-Transport-Security "max-age=63072000; includeSubDomains; preload" always;` |
| `add_header X-A "a" X-B "b";` | 想一条指令加两个头 | 拆成两条 `add_header` |
| `add_header X-A "b" always;`（Nginx < 1.7.5） | 老版本不支持 `always` | 去掉 `always` |
| 模板渲染后两行被拼成一行 | Helm/YAML 缩进或 `---` 分隔出错 | 渲染后先 `nginx -t` |

> ⚠️ 最隐蔽的一种：**值里有空格却没引号**。例如 HSTS、`Cache-Control` 这类多参数头，
> 手写时很容易漏引号，表现就是这条 `invalid number of arguments`。
> 空格与引号的完整行为（本地实测矩阵）见 §2.3。

### 2.3 空格与引号：实测行为矩阵

> **先说结论：空格本身无害，"值里的空格"才有害。**

Nginx 配置解析器（`ngx_conf_file.c` → `ngx_conf_read_token()`）按"空白分隔 token"处理：

| 规则 | 说明 |
|:---|:---|
| 空格 / Tab / 换行 / CR | 都是**分隔符**，连续多个算一个 |
| `"` 或 `'` 引号内 | 算**一个 token**，引号内的空格**原样保留** |
| `#` 出现在 token 开头 | 开始注释直到行尾（token 中间的 `#` 不是注释） |

→ 所以：**指令与参数之间、参数与参数之间的多余空格不会影响结果**；
**只有"未加引号的值内部出现空格"才会把 1 个参数拆成多个参数**，从而触发本节的报错。

#### 2.3.1 实测矩阵（nginx/1.31.11，`nginx:alpine`，逐条 `nginx -t`）

| # | 写法 | 实测结果 |
|:---|:---|:---|
| 1 | `add_header X-Foo bar;` | OK |
| 2 | `add_header␠␠␠X-Foo␠␠␠bar␠␠␠;` | **OK**（多余空格被忽略）|
| 3 | `add_header X-Foo bar baz;` | `invalid parameter "baz"`（3 参时第 3 个只能是 `always`）|
| 4 | `add_header Strict-Transport-Security max-age=63072000 includeSubDomains preload;` | **`invalid number of arguments in "add_header" directive`**（拆成 4 个参数）|
| 5 | `add_header Strict-Transport-Security "max-age=63072000; includeSubDomains; preload" always;` | OK |
| 6 | `add_header X-Foo;` | `invalid number of arguments`（1 个参数）|
| 7 | `add_header X-Foo bar always extra;` | `invalid number of arguments`（4 个参数）|
| 8 | `add_header<TAB>X-Foo<TAB>bar;` | OK（Tab 等同空格）|
| 9 | 值换行：`add_header X-Foo bar`↵`baz;` | `invalid parameter "baz"`，**报错行号指向第 2 行**（指令结束处，不是写错的那行）|
| 10 | 引号内换行：`add_header X-Foo "bar`↵`baz";` | 配置 OK，但**响应头被拆成两行**，客户端报 `bad header line` |
| 11 | `add_header X-Foo bar # comment`（漏 `;`）| `invalid number of arguments`（注释吃掉 `;`，下一行的 token 被并进来）|
| 12 | `add_header X-Foo ;`（模板渲染出空值）| `invalid number of arguments`（1 个参数）|
| 13 | `add_header X-Foo bar"baz";` | OK，但值是 `bar"baz"`（**引号字符没被去掉**）|
| 14 | `add_header X-Foo "a;b";` | OK（引号内的 `;` 不算结束符）|
| 15 | `add_headerX-Foo "bar";`（指令名后无空格）| `unknown directive "add_headerX-Foo"` |
| 16 | `add_header X-Foo bar always;` | OK |
| 17 | `add_header X-Foo a#b;` | OK（`#` 不在 token 开头 → 不是注释）|
| 18 | `add_header X-Foo bar ;`（`;` 前有空格）| OK |
| 19 | `add_header X-Foo "a␠␠b";` | OK，响应头值 `a␠␠b`（**两个空格都保留**）|
| 20 | `add_header X-Foo "bar ";` | OK，响应头值 `bar␠`（**尾随空格保留**）|
| 21 | `add_header X-Foo bar Always;` | `invalid parameter "Always"`（`always` **大小写敏感**）|
| 22 | `add_header X-A "a" add_header X-B "b";` | `invalid number of arguments`（一条指令只能加一个头）|

> **一键复现**：`bash webservice/nginx/docs/nginx-add-header-space-check.sh`
> （自动选本机 nginx 或 docker；23 个用例全部与上表一致时退出码为 0）

#### 2.3.2 三条判断规则

1. **看到 `invalid number of arguments` 就去数 token**：从报错行到 `;` 之间，被空白分隔的片段数必须正好是 **2 或 3**。
2. **"值里有空格" 优先加引号**：引号内的空格不改变参数个数；多值用 `,` 分隔
   （如 `"max-age=63072000, includeSubDomains"`）。
3. **报错行号 = 指令结束的那一行**：值跨行、或注释吃掉分号时，很容易看错位置。

#### 2.3.3 配置能过 `nginx -t` ≠ 值是对的

空格会**静默进入响应头**（本机起 nginx 后 `wget -S` 实测）：

| 配置 | 实际响应头 |
|:---|:---|
| `add_header X-Foo "a  b";` | `X-Foo: a  b`（双空格保留）|
| `add_header X-Foo "bar ";` | `X-Foo: bar `（尾随空格保留，部分严格客户端 / 安全扫描器会判不合规）|
| `add_header X-Foo "bar↵baz";` | 头被拆成 `X-Foo: bar` + `baz` 两行 → 客户端 `bad header line`（等同于头注入风险）|

→ **header 的值里不要留多余空格和换行**；确需多值时用 `,` 分隔。

## 3. 定位方法（按顺序做，30 秒内可闭环）

1. **直接看报错行号**
   ```bash
   sed -n '10,25p' /etc/nginx/conf.d/example-api.conf
   ```
   看第 17 行到底有几个参数（`add_header` 之后、`;` 之前的 token 数）。

2. **语法自检（改之前先测）**
   ```bash
   nginx -t          # 本机
   docker exec <container> nginx -t
   kubectl exec deploy/<nginx-deploy> -- nginx -t
   ```

3. **导出真正生效的配置**（确认是哪个文件在报错，尤其有多个 include 时）
   ```bash
   nginx -T 2>&1 | less          # 打印展开 include 后的完整配置
   ```

4. **确认版本**（决定能不能用 `always`）
   ```bash
   nginx -v
   ```

5. **确认加载顺序**：`nginx.conf` 的 `http` 块里 `include /etc/nginx/conf.d/*.conf;`
   → `conf.d` 里的 `server` 块与 `nginx.conf` 中的同名块是**并列合并**，不是覆盖；
   变量（如 `map`、`upstream`）需要在使用点之前定义。

## 4. 修复与上线流程

| 步骤 | 操作 | 目的 |
|:---|:---|:---|
| 1 | 修正参数个数（引号 / 拆分 / 去掉多余参数） | 让配置能解析 |
| 2 | `nginx -t` 通过后再动手 | 不把错误配置推上线 |
| 3 | `nginx -s reload`（平滑重载，不断连接） | 应用新配置 |
| 4 | 容器 / K8s：更新 ConfigMap 后滚动重启，确认不再 CrashLoopBackOff | 落到运行中的 Pod |
| 5 | CI 里加一步「渲染后 `nginx -t`」 | 模板类改动的最后一道闸 |

> **回滚思路**：K8s 中 ConfigMap 改坏了，先把 ConfigMap 回滚到上一个版本再重启 Pod；
> 不要在容器里直接改文件（重启即丢）。

## 5. 顺带记一笔：`add_header` 的继承陷阱

配置能启动 ≠ header 会生效。两条高频踩坑：

1. **继承是"全有或全无"**：只要当前层（`location`/`server`）写了 **任意一条** `add_header`，
   外层（`server`/`http`）的 `add_header` 就**全部不再生效**。
   → 想要外层的头，就把它们在当前层重新写一遍，或用较新版本 Nginx（≥ 1.29.4，先用 `nginx -v` 确认）
   的 `add_header_inherit merge;`。
2. **4xx/5xx 默认不带自定义头**：只有加了 `always` 的 `add_header` 才会在错误响应里出现
   （这既是安全头的常见坑，也是排查 CORS / 安全扫描时"头时有时无"的原因）。

## 6. 速查表

| 报错关键词 | 大概率原因 | 第一步动作 |
|:---|:---|:---|
| `invalid number of arguments in "add_header"` | 参数个数 ≠ 2/3（最常见：值里有空格没引号） | 看报错行，核对 token 数（见 §2.3）|
| `invalid parameter "xxx" in "add_header"` | 第 3 个参数不是 `always`（大小写敏感） | 改成 `always` 或删掉第 3 个参数 |
| `invalid number of arguments in "<其它指令>"` | 同类问题 | 查该指令的官方 Syntax |
| `directive is not terminated by ";"` | 漏分号 / 上一行被吞掉 | 看报错行及其上一行 |
| `unknown directive` | 指令名拼错 / 模块未编译 | `nginx -V` 看编译参数 |
| `"..." directive is not allowed here` | 上下文放错（`server` 里写了 `http` 级指令） | 查指令 Context |
| `unexpected ";"` | 多余分号 | 看报错行 |

## 7. 相关文档

- `nginx-conf.md`：Nginx 配置文件与最佳实践
- `nginx-header.md` / `nginx-header-debug.md`：header 相关行为与排查
- `cors-unified-guide.md`：CORS 授信模板（含大量 `add_header ... always` 用法）
- `nginx-add-header-space-check.sh`：§2.3 空格/引号行为矩阵的**一键复现脚本**（23 个用例）
