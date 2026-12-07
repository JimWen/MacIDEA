(() => {
  'use strict';

  const content = document.getElementById('content');
  const toc = document.getElementById('toc');
  const tocList = document.getElementById('toc-list');
  const tocToggle = document.getElementById('toc-toggle');
  const viewer = document.getElementById('image-viewer');
  const fullImage = document.getElementById('image-full');
  const imageClose = document.getElementById('image-close');
  let renderVersion = 0;
  const markmapInstances = new Map();
  let scrollCommandVersion = 0;
  let suppressScrollReportsUntil = 0;
  let scrollReportFrame = 0;
  const mermaidSvgCache = new Map();
  let lastRawBlockHtmls = [];

  let appliedCSSVariableKeys = [];

  function setTheme(theme, cssVariables) {
    document.documentElement.dataset.theme = theme === 'light' ? 'light' : 'dark';
    for (const key of appliedCSSVariableKeys) {
      document.documentElement.style.removeProperty(key);
    }
    appliedCSSVariableKeys = [];
    if (cssVariables && typeof cssVariables === 'object') {
      for (const [key, value] of Object.entries(cssVariables)) {
        if (typeof key === 'string' && key.startsWith('--') && typeof value === 'string') {
          document.documentElement.style.setProperty(key, value);
          appliedCSSVariableKeys.push(key);
        }
      }
    }
  }

  function scopedAssetURL(rawValue) {
    const raw = (rawValue || '').trim();
    if (!raw || raw.startsWith('#')) return raw;
    if (/^(https?:|data:|macidea-resource:)/i.test(raw)) return raw;
    if (raw.startsWith('//')) return `https:${raw}`;
    if (/^[a-z][a-z0-9+.-]*:/i.test(raw)) return '';

    const scope = raw.startsWith('/') ? 'workspace' : 'document';
    const path = raw.startsWith('/') ? raw.slice(1) : raw;
    return `macidea-resource://${scope}?path=${encodeURIComponent(path)}`;
  }

  function rewriteLocalAssets(root) {
    root.querySelectorAll('img[src], video[src], audio[src], source[src]').forEach(element => {
      const scoped = scopedAssetURL(element.getAttribute('src'));
      if (scoped) element.setAttribute('src', scoped);
      else element.removeAttribute('src');
    });
  }

  function renderMath(root) {
    if (!window.katex) return;
    root.querySelectorAll('[data-math-style]').forEach(element => {
      if (element.dataset.katexRendered === '1') return;
      const source = element.textContent || '';
      const displayMode = element.dataset.mathStyle === 'display';
      try {
        window.katex.render(source, element, {
          displayMode,
          throwOnError: false,
          strict: 'ignore',
          trust: false,
          output: 'htmlAndMathml'
        });
        element.dataset.katexRendered = '1';
        if (displayMode && element.closest('pre')) element.closest('pre').classList.add('math-block');
      } catch (_) {
        element.textContent = source;
      }
    });
  }

  async function copyText(text, button) {
    try {
      if (navigator.clipboard?.writeText) {
        await navigator.clipboard.writeText(text);
      } else {
        const textarea = document.createElement('textarea');
        textarea.value = text;
        textarea.style.position = 'fixed';
        textarea.style.opacity = '0';
        document.body.append(textarea);
        textarea.select();
        document.execCommand('copy');
        textarea.remove();
      }
      button.textContent = 'Copied';
      button.classList.add('copied');
      setTimeout(() => {
        button.textContent = 'Copy';
        button.classList.remove('copied');
      }, 1500);
    } catch (_) {
      // Clipboard may be restricted in headless contexts.
    }
  }

  function enhanceCodeBlocks(root) {
    root.querySelectorAll('pre').forEach(pre => {
      if (pre.classList.contains('math-block') || pre.parentElement?.classList.contains('code-block-shell')) {
        return;
      }
      const code = pre.querySelector(':scope > code');
      if (!code || code.matches('.language-mermaid, .language-markmap, [data-math-style]')) {
        return;
      }
      const languageClass = Array.from(code.classList).find(name => name.startsWith('language-'));
      const language = languageClass ? languageClass.slice('language-'.length) : 'code';

      const shell = document.createElement('div');
      shell.className = 'code-block-shell';
      if (pre.dataset.sourcepos) shell.dataset.sourcepos = pre.dataset.sourcepos;

      const header = document.createElement('div');
      header.className = 'code-block-header';

      const label = document.createElement('span');
      label.className = 'code-block-lang';
      label.textContent = language;

      const button = document.createElement('button');
      button.type = 'button';
      button.className = 'code-copy-button';
      button.textContent = 'Copy';
      button.addEventListener('click', () => copyText(code.textContent || '', button));

      header.append(label, button);
      pre.replaceWith(shell);
      shell.append(header, pre);
    });
  }

  async function renderMermaid(root, version) {
    if (!window.mermaid) return;
    const dark = document.documentElement.dataset.theme === 'dark';
    const themeKey = dark ? 'dark' : 'neutral';
    window.mermaid.initialize({
      startOnLoad: false,
      securityLevel: 'strict',
      theme: themeKey,
      fontFamily: '-apple-system, BlinkMacSystemFont, Segoe UI, sans-serif',
      flowchart: { htmlLabels: false, useMaxWidth: true },
      sequence: { useMaxWidth: true }
    });

    const diagrams = Array.from(root.querySelectorAll('pre > code.language-mermaid'));
    await Promise.all(diagrams.map(async (code, index) => {
      const source = code.textContent || '';
      const pre = code.parentElement;
      const cacheKey = `${themeKey}|${source}`;
      const cachedSvg = mermaidSvgCache.get(cacheKey);
      if (cachedSvg) {
        const shell = document.createElement('div');
        shell.className = 'diagram-shell mermaid-shell';
        if (pre.dataset.sourcepos) shell.dataset.sourcepos = pre.dataset.sourcepos;
        shell.innerHTML = cachedSvg;
        pre.replaceWith(shell);
        return;
      }
      try {
        const result = await window.mermaid.render(`macidea-mermaid-${version}-${index}`, source);
        if (version !== renderVersion) return;
        if (mermaidSvgCache.size >= 64) {
          const oldestKey = mermaidSvgCache.keys().next().value;
          mermaidSvgCache.delete(oldestKey);
        }
        mermaidSvgCache.set(cacheKey, result.svg);
        const shell = document.createElement('div');
        shell.className = 'diagram-shell mermaid-shell';
        if (pre.dataset.sourcepos) shell.dataset.sourcepos = pre.dataset.sourcepos;
        shell.innerHTML = result.svg;
        pre.replaceWith(shell);
        result.bindFunctions?.(shell);
      } catch (_) {
        pre.classList.add('diagram-source-fallback');
        const message = document.createElement('div');
        message.className = 'diagram-error';
        message.textContent = 'Mermaid could not render this diagram. Showing its source instead.';
        pre.before(message);
      }
    }));
  }

  function escapedMarkmapSource(source) {
    return source.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');
  }

  function destroyMarkmapsIn(root) {
    if (!root || root.nodeType !== Node.ELEMENT_NODE) return;
    if (markmapInstances.has(root)) {
      markmapInstances.get(root)?.destroy?.();
      markmapInstances.delete(root);
    }
    root.querySelectorAll('.markmap-shell').forEach(shell => {
      if (markmapInstances.has(shell)) {
        markmapInstances.get(shell)?.destroy?.();
        markmapInstances.delete(shell);
      }
    });
  }

  function destroyAllMarkmaps() {
    markmapInstances.forEach(instance => instance.destroy?.());
    markmapInstances.clear();
  }

  function renderMarkmaps(root) {
    if (!window.markmap?.Transformer || !window.markmap?.Markmap) return;

    root.querySelectorAll('pre > code.language-markmap').forEach(code => {
      const pre = code.parentElement;
      try {
        const transformer = new window.markmap.Transformer([]);
        const transformed = transformer.transform(escapedMarkmapSource(code.textContent || ''));
        const shell = document.createElement('div');
        shell.className = 'diagram-shell markmap-shell';
        if (pre.dataset.sourcepos) shell.dataset.sourcepos = pre.dataset.sourcepos;
        const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
        svg.setAttribute('aria-label', 'Markmap diagram');
        shell.append(svg);
        pre.replaceWith(shell);
        const instance = window.markmap.Markmap.create(svg, {
          autoFit: true,
          duration: 0,
          fitRatio: 0.92,
          maxWidth: 280,
          spacingHorizontal: 72,
          spacingVertical: 8
        }, transformed.root);
        markmapInstances.set(shell, instance);
        shell.querySelectorAll('a').forEach(anchor => {
          const href = anchor.getAttribute('href') || '';
          if (!/^(https?:|mailto:|#)/i.test(href)) anchor.removeAttribute('href');
        });
      } catch (_) {
        pre.classList.add('diagram-source-fallback');
        const message = document.createElement('div');
        message.className = 'diagram-error';
        message.textContent = 'Markmap could not render this diagram. Showing its source instead.';
        pre.before(message);
      }
    });
  }

  function buildTOC() {
    tocList.replaceChildren();
    const headings = Array.from(content.querySelectorAll('h1, h2, h3'));
    const ids = new Set();
    headings.forEach((heading, index) => {
      let id = heading.id || `macidea-heading-${index + 1}`;
      const base = id;
      let suffix = 2;
      while (ids.has(id)) id = `${base}-${suffix++}`;
      ids.add(id);
      heading.id = id;

      const link = document.createElement('a');
      link.href = `#${id}`;
      link.dataset.level = heading.tagName.slice(1);
      link.textContent = heading.textContent.trim() || `Section ${index + 1}`;
      link.addEventListener('click', event => {
        event.preventDefault();
        heading.scrollIntoView({ behavior: 'smooth', block: 'start' });
        closeTOC();
      });
      tocList.append(link);
    });

    tocToggle.hidden = headings.length === 0;
    if (headings.length === 0) closeTOC();
  }

  function closeTOC() {
    toc.hidden = true;
    tocToggle.setAttribute('aria-expanded', 'false');
  }

  function toggleTOC() {
    const opening = toc.hidden;
    toc.hidden = !opening;
    tocToggle.setAttribute('aria-expanded', String(opening));
  }

  function closeImage() {
    viewer.hidden = true;
    fullImage.removeAttribute('src');
    fullImage.alt = '';
  }

  function setupImages(root) {
    root.querySelectorAll('img').forEach(image => {
      if (image.dataset.viewerBound === '1') return;
      image.dataset.viewerBound = '1';
      image.loading = 'lazy';
      image.addEventListener('click', () => {
        if (!image.currentSrc && !image.src) return;
        fullImage.src = image.currentSrc || image.src;
        fullImage.alt = image.alt || '';
        viewer.hidden = false;
      });
    });
  }

  function currentScrollRatio() {
    const extent = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
    return extent > 0 ? window.scrollY / extent : 0;
  }

  function restoreScrollRatio(ratio) {
    const extent = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
    window.scrollTo(0, Math.max(0, Math.min(1, ratio)) * extent);
  }

  function reportScrollRatio() {
    scrollReportFrame = 0;
    if (performance.now() < suppressScrollReportsUntil) return;
    const handler = window.webkit?.messageHandlers?.markdownScrollSync;
    handler?.postMessage(currentScrollRatio());
  }

  function scheduleScrollReport() {
    if (scrollReportFrame) return;
    scrollReportFrame = requestAnimationFrame(reportScrollRatio);
  }

  function setScrollRatio(ratio) {
    scrollCommandVersion += 1;
    suppressScrollReportsUntil = performance.now() + 120;
    restoreScrollRatio(Number.isFinite(ratio) ? ratio : 0);
    return true;
  }

  /**
   * Patches top-level block elements incrementally so editing one paragraph
   * leaves unchanged Mermaid diagrams, Markmaps, and KaTeX blocks intact
   * with zero visual flicker.
   */
  async function patchContentBlocks(html, themeChanged, version) {
    const template = document.createElement('template');
    template.innerHTML = html;
    const incomingNodes = Array.from(template.content.childNodes);
    const incomingSignatures = incomingNodes.map(node =>
      node.nodeType === Node.ELEMENT_NODE ? node.outerHTML : `#text:${node.textContent}`
    );

    if (themeChanged || content.childNodes.length !== lastRawBlockHtmls.length) {
      destroyAllMarkmaps();
      content.replaceChildren(...incomingNodes);
      lastRawBlockHtmls = incomingSignatures;
      rewriteLocalAssets(content);
      renderMath(content);
      enhanceCodeBlocks(content);
      renderMarkmaps(content);
      setupImages(content);
      await renderMermaid(content, version);
      return;
    }

    const dirtyRoots = [];
    const maxLen = Math.max(incomingNodes.length, lastRawBlockHtmls.length);
    for (let i = 0; i < maxLen; i++) {
      if (i >= incomingNodes.length) {
        while (content.childNodes.length > incomingNodes.length) {
          destroyMarkmapsIn(content.lastChild);
          content.lastChild?.remove();
        }
        break;
      }
      if (incomingSignatures[i] === lastRawBlockHtmls[i]) {
        continue;
      }
      const wrapper = document.createElement('div');
      wrapper.append(incomingNodes[i]);
      rewriteLocalAssets(wrapper);
      renderMath(wrapper);
      enhanceCodeBlocks(wrapper);
      renderMarkmaps(wrapper);
      setupImages(wrapper);
      const patchedNode = wrapper.firstChild;
      if (patchedNode) {
        if (i < content.childNodes.length) {
          destroyMarkmapsIn(content.childNodes[i]);
          content.replaceChild(patchedNode, content.childNodes[i]);
        } else {
          content.append(patchedNode);
        }
        if (patchedNode.nodeType === Node.ELEMENT_NODE) {
          dirtyRoots.push(patchedNode);
        }
      }
    }
    lastRawBlockHtmls = incomingSignatures;
    for (const root of dirtyRoots) {
      await renderMermaid(root, version);
    }
  }

  async function update(payload) {
    const version = ++renderVersion;
    const initialScrollCommandVersion = scrollCommandVersion;
    const scrollRatio = currentScrollRatio();
    const prevTheme = document.documentElement.dataset.theme;
    const prevThemeKey = document.documentElement.dataset.themeKey || '';
    setTheme(payload?.appearance, payload?.cssVariables);
    const nextThemeKey = payload?.themeKey || document.documentElement.dataset.theme;
    document.documentElement.dataset.themeKey = nextThemeKey;
    const themeChanged = prevTheme !== document.documentElement.dataset.theme || prevThemeKey !== nextThemeKey;
    await patchContentBlocks(payload?.html || '', themeChanged, version);
    if (version !== renderVersion) return false;
    buildTOC();
    if (initialScrollCommandVersion === scrollCommandVersion) {
      requestAnimationFrame(() => restoreScrollRatio(scrollRatio));
    }
    return true;
  }

  tocToggle.addEventListener('click', event => {
    event.stopPropagation();
    toggleTOC();
  });
  document.addEventListener('click', event => {
    if (!toc.hidden && !toc.contains(event.target) && event.target !== tocToggle) closeTOC();
  });
  viewer.addEventListener('click', event => {
    if (event.target === viewer || event.target === imageClose) closeImage();
  });
  imageClose.addEventListener('click', closeImage);
  document.addEventListener('keydown', event => {
    if (event.key === 'Escape') {
      closeTOC();
      closeImage();
    }
  });
  window.addEventListener('scroll', scheduleScrollReport, { passive: true });

  window.MacIDEAPreview = Object.freeze({ update, setScrollRatio });
})();
