# Cookie Sync 扩展

包内扩展版本为 `0.5.6`。扩展把当前浏览器的 YouTube 和 Bilibili Cookie 写入
MPV WebLab 的本机安装目录。每个站点只有一份本机 Cookie 文件，多开浏览器时，
同站点的后一次同步会覆盖前一次结果。

## Chrome

1. 打开 `chrome://extensions`。
2. 开启右上角“开发者模式”。
3. 点击“加载已解压的扩展程序”。
4. 选择 `<安装目录>\weblab-cookie-extension`。
5. 确认名称为 `MPV WebLab · Cookie Sync`，版本为 `0.5.6`。

## Edge

1. 打开 `edge://extensions`。
2. 开启“开发人员模式”。
3. 点击“加载解压缩的扩展”。
4. 选择同一个 `<安装目录>\weblab-cookie-extension`。
5. 确认名称和版本与 Chrome 一致。

扩展 ID 应固定为：

```text
mkfocliccanidollbpnmaedkbmadjdai
```

如果扩展显示“Native Host 不可用”，先运行 `<安装目录>\maintenance\installer\Test-MPVWebLab.ps1`。
若只有扩展未更新，在扩展管理页面点击一次“重新加载”，不需要重复删除和安装。

## Firefox

Firefox 140 及以上可使用相同的扩展代码。安装或升级整合包时会为
`@mpv-weblab-cookie-sync` 注册本机同步程序。扩展同步常规窗口默认 Cookie
库里的 YouTube 和 Bilibili Cookie。

- 有 Mozilla 签名的 XPI 时，在 `about:addons` 的扩展页选择「从文件安装附加组件」。
  已安装的 Firefox 签名版 `0.5.5` 可以继续使用。
- 测试本地构建时，打开 `about:debugging#/runtime/this-firefox`，点击「临时载入附加组件」，
  选择 `<安装目录>\weblab-cookie-extension-firefox\manifest.json`。重启 Firefox 后需要重新载入。

安装时确认网站内容权限，扩展弹窗中的「检查」可验证本机程序连通性，
「立即同步」可验证两个站点的状态。常规版长期安装所需的签名由 Mozilla 提供。

