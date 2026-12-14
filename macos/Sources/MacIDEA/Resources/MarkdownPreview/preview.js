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
  let generation = '';
  let mermaidRenderCount = 0;
  let domPatchCount = 0;
  const dependencies = new Map();

  function loadDependency(name) {
    if (!dependencies.has(name)) {
      const promise = new Promise((resolve, reject) => {
        const css = name.endsWith('.css');
        const node = document.createElement(css ? 'link' : 'script');
        node.onload = resolve;
        node.onerror = () => {
          dependencies.delete(name);
          node.remove();
          reject(new Error('Preview dependency unavailable: ' + name));
        };
        if (css) {
          node.rel = 'stylesheet';
          node.href = 'vendor/' + name;
        } else {
          node.src = 'vendor/' + name;
        }
        document.head.append(node);
      });
      dependencies.set(name, promise);
    }
    return dependencies.get(name);
  }

  function setLayoutMode(mode) {
    document.documentElement.dataset.layout = mode === 'narrow' ? 'narrow' : 'wide';
  }

  function stats() { return { mermaidRenderCount, domPatchCount }; }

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

  function scopedAssetURL(rawValue, generation) {
    const raw = (rawValue || '').trim();
    if (!raw || raw.startsWith('#') || /^(https?:|data:)/i.test(raw)) return raw;
    if (raw.startsWith('//')) return `https:${raw}`;
    let scope, path, fragment = '';
    if (/^macidea-resource:/i.test(raw)) {
      let url;
      try { url = new URL(raw); } catch (_) { return ''; }
      if (url.username || url.password || url.port || (url.pathname && url.pathname !== '/') ||
          !['workspace', 'document'].includes(url.host) || url.searchParams.getAll('path').length !== 1) return '';
      scope = url.host;
      fragment = url.hash;
      path = url.searchParams.get('path');
    } else {
      if (/^[a-z][a-z0-9+.-]*:/i.test(raw)) return '';
      scope = raw.startsWith('/') ? 'workspace' : 'document';
      const hash = raw.indexOf('#');
      if (hash >= 0) fragment = raw.slice(hash);
      const encodedPath = raw.split(/[?#]/, 1)[0];
      try { path = decodeURIComponent(scope === 'workspace' ? encodedPath.slice(1) : encodedPath); }
      catch (_) { return ''; }
    }
    if (!path || path.includes('\0') || path.startsWith('/') || !/^[0-9]+$/.test(generation)) return '';
    return `macidea-resource://${scope}?path=${encodeURIComponent(path)}&gen=${generation}${fragment}`;
  }

  function rewriteLocalAssets(root, generation) {
    root.querySelectorAll('img[src], video[src], audio[src], source[src]').forEach(element => {
      const scoped = scopedAssetURL(element.getAttribute('src'), generation);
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

  let diagramSequence = 0;
  let renderingDiagrams = false;
  const visibleDiagrams = new Set();
  const renderingCodes = new WeakSet();
  const observedDiagrams = new Set();
  const diagramObserver = new IntersectionObserver(entries => {
    for (const entry of entries) {
      if (entry.isIntersecting) visibleDiagrams.add(entry.target);
      else visibleDiagrams.delete(entry.target);
    }
    void renderVisibleDiagrams();
  }, { rootMargin: '128px' });

  function forgetDiagram(code) {
    diagramObserver.unobserve(code);
    observedDiagrams.delete(code);
    visibleDiagrams.delete(code);
  }

  function observeDiagrams() {
    for (const code of observedDiagrams) {
      if (!content.contains(code)) forgetDiagram(code);
    }
    for (const code of content.querySelectorAll('pre > code.language-mermaid')) {
      if (!observedDiagrams.has(code) && !renderingCodes.has(code) && !code.parentElement.querySelector('.diagram-error')) {
        observedDiagrams.add(code);
        diagramObserver.observe(code);
      }
    }
  }

  function diagramError(pre, text) {
    pre.classList.add('diagram-source-fallback');
    const message = document.createElement('span');
    message.className = 'diagram-error';
    message.textContent = text;
    pre.prepend(message);
  }

  async function renderVisibleDiagrams() {
    if (renderingDiagrams) return;
    renderingDiagrams = true;
    try {
      while (visibleDiagrams.size) {
        const code = visibleDiagrams.values().next().value;
        forgetDiagram(code);
        if (!content.contains(code)) continue;
        renderingCodes.add(code);
        try { await renderDiagram(code); } finally { renderingCodes.delete(code); }
        // Give WebKit a presentation opportunity between CPU-heavy diagrams.
        if (visibleDiagrams.size) await new Promise(resolve => setTimeout(resolve, 0));
      }
    } finally {
      renderingDiagrams = false;
    }
  }

  async function renderDiagram(code) {
    const source = code.textContent || '';
    const pre = code.parentElement;
    const theme = document.documentElement.dataset.theme === 'dark' ? 'dark' : 'neutral';
    const cacheKey = `${theme}|${source}`;
    try {
      let svg = mermaidSvgCache.get(cacheKey);
      let bind;
      if (!svg) {
        await loadDependency('mermaid.min.js');
        if (!content.contains(pre)) return;
        window.mermaid.initialize({
          startOnLoad: false, securityLevel: 'strict', theme,
          fontFamily: '-apple-system, BlinkMacSystemFont, Segoe UI, sans-serif',
          flowchart: { htmlLabels: false, useMaxWidth: true }, sequence: { useMaxWidth: true }
        });
        mermaidRenderCount++;
        const result = await window.mermaid.render(`macidea-mermaid-${++diagramSequence}`, source);
        if (!content.contains(pre)) return;
        svg = result.svg;
        bind = result.bindFunctions;
        if (mermaidSvgCache.size >= 64) mermaidSvgCache.delete(mermaidSvgCache.keys().next().value);
        mermaidSvgCache.set(cacheKey, svg);
      }
      const shell = document.createElement('div');
      shell.className = 'diagram-shell mermaid-shell';
      if (pre.dataset.sourcepos) shell.dataset.sourcepos = pre.dataset.sourcepos;
      shell.innerHTML = svg;
      pre.replaceWith(shell);
      bind?.(shell);
    } catch (_) {
      if (content.contains(pre)) diagramError(pre, 'Mermaid could not render this diagram. Showing its source instead.');
    }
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

  function renderMarkmaps(root) {
    if (!window.markmap?.Transformer || !window.markmap?.Markmap) return;

    root.querySelectorAll('pre > code.language-markmap').forEach(code => {
      const pre = code.parentElement;
      let shell;
      try {
        const transformer = new window.markmap.Transformer([]);
        const transformed = transformer.transform(escapedMarkmapSource(code.textContent || ''));
        shell = document.createElement('div');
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
        if (shell?.isConnected) shell.replaceWith(pre);
        diagramError(pre, 'Markmap could not render this diagram. Showing its source instead.');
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
    window.scrollTo({ top: Math.max(0, Math.min(1, ratio)) * extent, behavior: 'instant' });
  }

  function reportScrollRatio() {
    scrollReportFrame = 0;
    if (performance.now() < suppressScrollReportsUntil) return;
    const handler = window.webkit?.messageHandlers?.markdownScrollSync;
    handler?.postMessage({ generation, ratio: currentScrollRatio() });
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
  function blockSignature(node) {
    if (node.nodeType !== Node.ELEMENT_NODE) return '#text:' + node.textContent;
    // Comrak moves source positions after an edit above an otherwise identical block.
    // Strip only attributes on actual elements, preserving literal text and code.
    const positions = [node, ...node.querySelectorAll('[data-sourcepos]')]
      .filter(element => element.hasAttribute('data-sourcepos'))
      .map(element => [element, element.getAttribute('data-sourcepos')]);
    for (const [element] of positions) element.removeAttribute('data-sourcepos');
    const signature = node.outerHTML;
    for (const [element, value] of positions) element.setAttribute('data-sourcepos', value);
    return signature;
  }

  function patchContentBlocks(html, reset) {
    const template = document.createElement('template');
    template.innerHTML = html;
    const incoming = Array.from(template.content.childNodes);
    const signatures = incoming.map(blockSignature);
    rewriteLocalAssets(template.content, generation);
    const old = Array.from(content.childNodes);
    const available = new Map();
    if (!reset && old.length === lastRawBlockHtmls.length) {
      for (let i = old.length - 1; i >= 0; i--) {
        const key = lastRawBlockHtmls[i];
        if (!available.has(key)) available.set(key, []);
        available.get(key).push(old[i]);
      }
    }
    const keep = new Set();
    const next = incoming.map((node, index) => {
      const prior = available.get(signatures[index])?.pop();
      if (!prior) return node;
      keep.add(prior);
      if (prior.dataset && node.dataset?.sourcepos) prior.dataset.sourcepos = node.dataset.sourcepos;
      return prior;
    });
    for (const node of old) {
      if (!keep.has(node)) {
        destroyMarkmapsIn(node);
        node.remove();
        domPatchCount++;
      }
    }
    let cursor = content.firstChild;
    for (const node of next) {
      if (node !== cursor) {
        content.insertBefore(node, cursor);
        domPatchCount++;
      }
      cursor = node.nextSibling;
    }
    lastRawBlockHtmls = signatures;
  }

  async function enhanceMath(version) {
    if (!content.querySelector('[data-math-style]:not([data-katex-rendered])')) return;
    await Promise.all([loadDependency('katex.min.css'), loadDependency('katex.min.js')]);
    if (version === renderVersion) renderMath(content);
  }

  async function enhanceMarkmaps(version) {
    if (!content.querySelector('pre > code.language-markmap')) return;
    await loadDependency('d3.min.js');
    await loadDependency('markmap-lib.min.js');
    await loadDependency('markmap-view.min.js');
    if (version === renderVersion) renderMarkmaps(content);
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
    const nextGeneration = String(payload?.generation ?? '');
    const scopeChanged = generation !== nextGeneration;
    if (scopeChanged) closeImage();
    generation = nextGeneration;
    patchContentBlocks(payload?.html || '', themeChanged || scopeChanged);
    enhanceCodeBlocks(content);
    setupImages(content);
    observeDiagrams();
    // Rich rendering stays outside the host's serialized payload/layout/scroll slot.
    void Promise.allSettled([enhanceMath(version), enhanceMarkmaps(version)]);
    buildTOC();
    if (initialScrollCommandVersion === scrollCommandVersion) {
      requestAnimationFrame(() => {
        if (version === renderVersion && initialScrollCommandVersion === scrollCommandVersion) {
          restoreScrollRatio(scopeChanged ? 0 : scrollRatio);
        }
      });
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

  window.MacIDEAPreview = Object.freeze({ update, setScrollRatio, setLayoutMode, stats });
})();
