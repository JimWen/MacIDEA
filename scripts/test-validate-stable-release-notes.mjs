#!/usr/bin/env node

import assert from "node:assert/strict";
import test from "node:test";

import { validateStableReleaseNotes } from "./validate-stable-release-notes.mjs";

const validNotes = `## 中文

MacIDEA v0.2.0 正式发布。

### 本版本目标

围绕原生轻量高性能与多场景开箱即用，补齐核心研发体验并消除高频性能瓶颈。

### 下载

- [macOS Apple Silicon (arm64)](https://example.com/arm64.dmg)

### 重点更新

本次更新按功能新增、功能增强与问题修复分类说明：

#### ✨ 功能新增

- 新增内置 HTTP Client 工具窗口与独立 About 窗口。

#### ⚡ 功能增强

- 提升大文件打开、滚动与 Git 日志刷新性能。

#### 🛠 问题修复

- 修复中文系统下默认英文界面混出中文的问题。

### 升级说明

请打开 DMG 并将 MacIDEA.app 拖入应用程序。

### 兼容性与已知问题

需要 macOS 13 (Ventura) 或更高版本。

[完整变更](https://example.com/compare)

---

## English

MacIDEA v0.2.0 is now available.

### Release Goal

Deliver a faster native macOS workflow with built-in HTTP testing, large-file browsing, and hot-path optimizations.

### Downloads

- [macOS Apple Silicon (arm64)](https://example.com/arm64.dmg)

### Highlights

Changes are organized into new features, enhancements, and bug fixes:

#### ✨ New Features

- Added a built-in HTTP Client tool window and dedicated About MacIDEA window.

#### ⚡ Enhancements

- Faster large-file opening, scrolling, and smart Git Log refresh.

#### 🛠 Bug Fixes

- Fixed mixed-language UI leakage on Chinese macOS systems in default English mode.

### Upgrade instructions

Open the DMG and drag MacIDEA.app to Applications.

### Compatibility and known issues

Requires macOS 13 (Ventura) or later.

[Full changelog](https://example.com/compare)
`;

test("accepts complete bilingual stable release notes with goal and three categories", () => {
  assert.doesNotThrow(() => validateStableReleaseNotes(validNotes, "valid.md"));
});

test("rejects whitespace-only release notes", () => {
  assert.throws(
    () => validateStableReleaseNotes(" \n\t\n", "whitespace.md"),
    /file must contain non-whitespace content/,
  );
});

test("rejects a missing language section", () => {
  const chineseOnly = validNotes.slice(0, validNotes.indexOf("## English"));
  assert.throws(
    () => validateStableReleaseNotes(chineseOnly, "missing-english.md"),
    /required heading "## English" must appear exactly once/,
  );
});

test("rejects missing release goal section", () => {
  const missingGoal = validNotes.replace(
    "### 本版本目标\n\n围绕原生轻量高性能与多场景开箱即用，补齐核心研发体验并消除高频性能瓶颈。\n\n",
    "",
  );
  assert.throws(
    () => validateStableReleaseNotes(missingGoal, "missing-goal.md"),
    /required heading "### 本版本目标" must appear exactly once/,
  );
});

test("rejects required headings in the wrong order", () => {
  const outOfOrder = validNotes
    .replace("### 下载", "### TEMP")
    .replace("### 重点更新", "### 下载")
    .replace("### TEMP", "### 重点更新");
  assert.throws(
    () => validateStableReleaseNotes(outOfOrder, "out-of-order.md"),
    /required heading "### 重点更新" is out of order/,
  );
});

test("rejects category headings in the wrong order", () => {
  const wrongCategories = validNotes
    .replace("#### ✨ 功能新增", "#### TEMP")
    .replace("#### 🛠 问题修复", "#### ✨ 功能新增")
    .replace("#### TEMP", "#### 🛠 问题修复");
  assert.throws(
    () => validateStableReleaseNotes(wrongCategories, "wrong-categories.md"),
    /is out of order under "### 重点更新"/,
  );
});

test("rejects mismatched Chinese and English highlight categories", () => {
  const mismatched = validNotes.replace(
    "\n#### 🛠 Bug Fixes\n\n- Fixed mixed-language UI leakage on Chinese macOS systems in default English mode.\n",
    "\n",
  );
  assert.throws(
    () => validateStableReleaseNotes(mismatched, "mismatched-categories.md"),
    /Chinese and English highlight categories must match/,
  );
});

test("rejects an empty required section", () => {
  const emptyDownloads = validNotes.replace(
    "### 下载\n\n- [macOS Apple Silicon (arm64)](https://example.com/arm64.dmg)\n\n### 重点更新",
    "### 下载\n\n### 重点更新",
  );
  assert.throws(
    () => validateStableReleaseNotes(emptyDownloads, "empty-downloads.md"),
    /section "### 下载" must contain content before the next heading/,
  );
});

test("ignores required-looking headings inside fenced code blocks", () => {
  const missingEnglish = validNotes.slice(0, validNotes.indexOf("## English"));
  const fencedHeadings = `${missingEnglish}\n\`\`\`markdown\n## English\n### Release Goal\n### Downloads\n### Highlights\n### Upgrade instructions\n### Compatibility and known issues\n\`\`\`\n`;
  assert.throws(
    () => validateStableReleaseNotes(fencedHeadings, "fenced.md"),
    /required heading "## English" must appear exactly once; found 0/,
  );
});
