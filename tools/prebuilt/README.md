# 仓库自带的生成头

这里的头是从 Firefox 引擎源码里的生成脚本做出来的成品，**不是手写的**。

| 文件 | 来源 | 生成方式 |
|---|---|---|
| `ErrorList.h` | `xpcom/base/ErrorList.py`（tag `FIREFOX_162_0_RELEASE`） | `error_list_h(sys.stdout)` |

## 为什么要放一份在仓库里

`dist/include/ErrorList.h` 是 `mach build export` 期间现生成的，`patches/` 里没有任何补丁动过它。
但把 `dist/` 存进 Actions 缓存再取回来时，这个文件**不一定还在**（实测两次，缓存命中后
`dist/include` 里就是没有它），于是下一轮在 30 秒内就被 `检查产物` 判死。

所以让它随仓库走：不管缓存完整与否，构建开始时先把它补进 `dist/include`，
`nsError.h` 就能编过。生成脚本没变、补丁没碰它，内容就是确定的。

## 为什么放在 tools/prebuilt 而不是 tools/development

工作流的缓存指纹是 `patches/` + `tools/development/` 的内容哈希。
把这份头放进 `tools/development/` 会让指纹变化、缓存必然失效，每次都要重走
12 分钟全流程；放在 `tools/prebuilt/` 则指纹不动，缓存命中后一两分钟就能到编译。

## 重新生成

```bash
curl -sfL -o /tmp/ErrorList.py \
  https://raw.githubusercontent.com/mozilla-firefox/firefox/FIREFOX_162_0_RELEASE/xpcom/base/ErrorList.py
python3 - <<'PY'
import importlib.util, io
spec = importlib.util.spec_from_file_location('el', '/tmp/ErrorList.py')
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
buf = io.StringIO(); m.error_list_h(buf)
open('ErrorList.h', 'w').write(buf.getvalue())
PY
```
