#!/usr/bin/env node
// Writes MODELS.md from the table inside the app: node Scripts/list-models.mjs
import { readFileSync, writeFileSync } from 'node:fs';

const root = new URL('..', import.meta.url);
const source = readFileSync(new URL('Sources/TankLight/Lamp/ModelData.swift', root), 'utf8');
const { models, older } = JSON.parse(source.slice(source.indexOf('{"tables"'), source.lastIndexOf('}') + 1));

const names = (list) => [...list].sort((a, b) => a.localeCompare(b, 'en', { numeric: true })).map((name) => `- ${name}`).join('\n');

writeFileSync(new URL('MODELS.md', root), `# 灯具型号

不知道自己的灯是什么型号？打开 TankLight 的“添加灯具”窗口，附近的灯会以型号显示。

作者实际用过的只有 NL-5S-530-S41 和 NL-6S-6140-P32。其他型号使用同一套蓝牙协议和厂家自己的参数表，应该可以用；如果你试过，欢迎告诉我们结果。

## 支持的 ${models.length} 个型号

${names(models.map((model) => model.name))}

## 暂不支持

<details>
<summary>上一代的 ${older.length} 个型号</summary>

${names(older)}

</details>
`);
