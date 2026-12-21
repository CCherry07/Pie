//
//  BrowserScripts.swift
//  PiCode
//
//  Dual-world JavaScript payloads injected into `PiWebView`:
//    - Page World (`.page`): strictly read-only, non-invasive telemetry for
//      console logs, uncaught errors, fetch/XHR metadata, and selection presence.
//      Never consumes response streams or exposes host capabilities to page JS.
//    - Isolated World (`.world(name: "pie.inspector")`): Shadow-DOM element
//      picker overlay & metadata extractor isolated from page CSS/globals.
//

import Foundation
import WebKit

@MainActor
enum BrowserScripts {
    static var telemetryWorld: WKContentWorld { .page }
    // Strongly retained named worlds so WebKit keeps their JSGlobalObject alive
    // across `callAsyncJavaScript` invocations (e.g. `window.__pieAutomationRefs`).
    static let inspectorWorld: WKContentWorld = .world(name: "pie.inspector")
    static let automationWorld: WKContentWorld = .world(name: "pie.automation")

    static let telemetryHandlerName = "pieTelemetry"
    static let inspectorHandlerName = "pieInspector"

    static var telemetryUserScript: WKUserScript {
        WKUserScript(
            source: telemetrySource,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: telemetryWorld
        )
    }

    // MARK: - Page-world read-only telemetry

    private static let telemetrySource = #"""
    (() => {
      if (window.__pieTelemetryInstalled) return;
      window.__pieTelemetryInstalled = true;

      const handler = () => window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.pieTelemetry;
      let queue = [];
      let flushTimer = null;

      function enqueue(evt) {
        if (!handler()) return;
        queue.push(evt);
        if (queue.length >= 40) {
          flush();
          return;
        }
        if (!flushTimer) {
          flushTimer = setTimeout(flush, 50);
        }
      }

      function flush() {
        if (flushTimer) {
          clearTimeout(flushTimer);
          flushTimer = null;
        }
        if (!queue.length) return;
        const batch = queue;
        queue = [];
        try {
          const h = handler();
          if (h) h.postMessage(batch);
        } catch (_) {}
      }

      function formatArg(arg, depth = 0, seen = new WeakSet()) {
        if (arg === null) return 'null';
        if (arg === undefined) return 'undefined';
        const t = typeof arg;
        if (t === 'string') return arg.length > 1500 ? arg.slice(0, 1499) + '…' : arg;
        if (t === 'number' || t === 'boolean' || t === 'bigint') return String(arg);
        if (t === 'symbol') return arg.toString();
        if (t === 'function') return `[Function ${arg.name || 'anonymous'}]`;
        if (arg instanceof Error) {
          return arg.stack ? `${arg.name}: ${arg.message}\n${arg.stack}` : `${arg.name}: ${arg.message}`;
        }
        if (depth > 2) return Object.prototype.toString.call(arg);
        if (t === 'object') {
          if (seen.has(arg)) return '[Circular]';
          seen.add(arg);
          if (Array.isArray(arg)) {
            const items = arg.slice(0, 20).map(v => formatArg(v, depth + 1, seen));
            if (arg.length > 20) items.push(`…+${arg.length - 20}`);
            return `[${items.join(', ')}]`;
          }
          try {
            const keys = Object.keys(arg).slice(0, 20);
            const pairs = keys.map(k => `${k}: ${formatArg(arg[k], depth + 1, seen)}`);
            if (Object.keys(arg).length > 20) pairs.push('…');
            return `{${pairs.join(', ')}}`;
          } catch (_) {
            return String(arg);
          }
        }
        return String(arg);
      }

      // Wrap console methods non-destructively.
      for (const level of ['log', 'info', 'warn', 'error']) {
        const orig = console[level];
        if (typeof orig !== 'function') continue;
        console[level] = function (...args) {
          try {
            const message = args.map(a => formatArg(a)).join(' ');
            const firstErr = args.find(a => a instanceof Error);
            enqueue({
              kind: 'console',
              level,
              message,
              stack: firstErr && firstErr.stack ? String(firstErr.stack) : '',
              sourceURL: location.href
            });
          } catch (_) {}
          return orig.apply(this, args);
        };
      }

      window.addEventListener('error', (event) => {
        try {
          enqueue({
            kind: 'pageError',
            level: 'error',
            message: event.message || (event.error && event.error.message) || 'Uncaught error',
            stack: event.error && event.error.stack ? String(event.error.stack) : '',
            sourceURL: event.filename || location.href,
            lineNumber: typeof event.lineno === 'number' ? event.lineno : 0
          });
        } catch (_) {}
      });

      window.addEventListener('unhandledrejection', (event) => {
        try {
          const reason = event.reason;
          const message = reason instanceof Error
            ? `${reason.name}: ${reason.message}`
            : `Unhandled rejection: ${formatArg(reason)}`;
          enqueue({
            kind: 'pageError',
            level: 'error',
            message,
            stack: reason && reason.stack ? String(reason.stack) : '',
            sourceURL: location.href
          });
        } catch (_) {}
      });

      // Lightweight fetch wrapper: metadata only, never touches response body/streams.
      if (typeof window.fetch === 'function') {
        const origFetch = window.fetch.bind(window);
        window.fetch = function (input, init) {
          const started = performance.now();
          let method = (init && init.method) ? String(init.method).toUpperCase() : 'GET';
          let url = '';
          try {
            if (typeof input === 'string') {
              url = input;
            } else if (input instanceof URL) {
              url = input.href;
            } else if (input && typeof input.url === 'string') {
              url = input.url;
              if (!init || !init.method) {
                method = (input.method || 'GET').toUpperCase();
              }
            }
          } catch (_) {}

          return origFetch(input, init).then(
            (response) => {
              try {
                enqueue({
                  kind: 'network',
                  transport: 'fetch',
                  method,
                  url: url || (response && response.url) || '',
                  status: response ? response.status : 0,
                  durationMs: Math.round(performance.now() - started),
                  errorText: response && !response.ok ? (response.statusText || `HTTP ${response.status}`) : ''
                });
              } catch (_) {}
              return response;
            },
            (err) => {
              try {
                enqueue({
                  kind: 'network',
                  transport: 'fetch',
                  method,
                  url,
                  durationMs: Math.round(performance.now() - started),
                  errorText: err && err.message ? String(err.message) : String(err)
                });
              } catch (_) {}
              throw err;
            }
          );
        };
      }

      // Lightweight XMLHttpRequest wrapper: metadata only.
      if (typeof XMLHttpRequest === 'function') {
        const origOpen = XMLHttpRequest.prototype.open;
        const origSend = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function (method, url) {
          this.__pieReq = { method: String(method || 'GET').toUpperCase(), url: String(url || '') };
          return origOpen.apply(this, arguments);
        };
        XMLHttpRequest.prototype.send = function () {
          const meta = this.__pieReq || { method: 'GET', url: '' };
          const started = performance.now();
          const report = (errorText) => {
            try {
              enqueue({
                kind: 'network',
                transport: 'xhr',
                method: meta.method,
                url: this.responseURL || meta.url,
                status: this.status || undefined,
                durationMs: Math.round(performance.now() - started),
                errorText: errorText || (this.status >= 400 ? (this.statusText || `HTTP ${this.status}`) : '')
              });
            } catch (_) {}
          };
          this.addEventListener('load', () => report(''), { once: true });
          this.addEventListener('error', () => report('Network error'), { once: true });
          this.addEventListener('timeout', () => report('Request timeout'), { once: true });
          this.addEventListener('abort', () => report('Request aborted'), { once: true });
          return origSend.apply(this, arguments);
        };
      }

      // Track text selection presence so PiWebView context menu knows whether to
      // prepend selection actions.
      let selTimer = null;
      let lastHasSelection = false;
      document.addEventListener('selectionchange', () => {
        if (selTimer) clearTimeout(selTimer);
        selTimer = setTimeout(() => {
          try {
            const text = (window.getSelection() && window.getSelection().toString() || '').trim();
            const hasSelection = text.length > 0;
            if (hasSelection !== lastHasSelection) {
              lastHasSelection = hasSelection;
              enqueue({ kind: 'selectionChanged', hasSelection });
            }
          } catch (_) {}
        }, 120);
      });
    })();
    """#

    // MARK: - Isolated-world Element Picker

    static let elementPickerStartJS = #"""
    (() => {
      if (window.__piePickerCleanup) {
        window.__piePickerCleanup();
      }

      const host = document.createElement('div');
      host.setAttribute('data-pie-picker-overlay', '1');
      Object.assign(host.style, {
        position: 'fixed',
        inset: '0',
        zIndex: '2147483647',
        pointerEvents: 'none'
      });

      const shadow = host.attachShadow({ mode: 'closed' });
      const style = document.createElement('style');
      style.textContent = `
        .box {
          position: fixed;
          box-sizing: border-box;
          border: 1.5px solid #0A84FF;
          background: rgba(10, 132, 255, 0.14);
          border-radius: 3px;
          pointer-events: none;
          display: none;
        }
        .badge {
          position: fixed;
          background: rgba(24, 24, 27, 0.92);
          color: #FFFFFF;
          font: 600 11px/1.35 -apple-system, BlinkMacSystemFont, ui-monospace, SFMono-Regular, monospace;
          padding: 3px 7px;
          border-radius: 6px;
          border: 1px solid rgba(255, 255, 255, 0.14);
          box-shadow: 0 4px 12px rgba(0, 0, 0, 0.28);
          white-space: nowrap;
          max-width: 360px;
          overflow: hidden;
          text-overflow: ellipsis;
          pointer-events: none;
          display: none;
        }
      `;
      const box = document.createElement('div');
      box.className = 'box';
      const badge = document.createElement('div');
      badge.className = 'badge';
      shadow.append(style, box, badge);
      (document.documentElement || document.body).appendChild(host);

      let currentTarget = null;

      function cssEscape(value) {
        if (window.CSS && typeof window.CSS.escape === 'function') {
          return window.CSS.escape(value);
        }
        return String(value).replace(/([^\w-])/g, '\\$1');
      }

      function buildSelector(el) {
        if (!el || el.nodeType !== 1) return '';
        const testId = el.getAttribute && el.getAttribute('data-testid');
        if (testId) return `${el.tagName.toLowerCase()}[data-testid="${testId.replace(/"/g, '\\"')}"]`;
        if (el.id) return `#${cssEscape(el.id)}`;

        const parts = [];
        let node = el;
        let depth = 0;
        while (node && node.nodeType === 1 && depth < 5) {
          let part = node.tagName.toLowerCase();
          if (node.id) {
            parts.unshift(`#${cssEscape(node.id)}`);
            break;
          }
          const classes = Array.from(node.classList || []).filter(c => c && !c.startsWith('__') && c.length < 40).slice(0, 2);
          if (classes.length) {
            part += '.' + classes.map(cssEscape).join('.');
          }
          const parent = node.parentElement;
          if (parent) {
            const siblings = Array.from(parent.children).filter(c => c.tagName === node.tagName);
            if (siblings.length > 1) {
              const index = siblings.indexOf(node) + 1;
              part += `:nth-of-type(${index})`;
            }
          }
          parts.unshift(part);
          if (node.tagName === 'BODY' || node.tagName === 'HTML') break;
          node = parent;
          depth++;
        }
        return parts.join(' > ');
      }

      function labelFor(el, rect) {
        let tag = el.tagName.toLowerCase();
        if (el.id) tag += `#${el.id}`;
        const classes = Array.from(el.classList || []).slice(0, 2);
        if (classes.length) tag += '.' + classes.join('.');
        return `${tag} · ${Math.round(rect.width)}×${Math.round(rect.height)}`;
      }

      let pendingMoveRaf = 0;
      let lastMoveX = 0;
      let lastMoveY = 0;

      function highlight(el) {
        if (el === currentTarget) return;
        if (!el || el === host || host.contains(el)) {
          box.style.display = 'none';
          badge.style.display = 'none';
          currentTarget = null;
          return;
        }
        currentTarget = el;
        const rect = el.getBoundingClientRect();
        box.style.display = 'block';
        box.style.left = `${rect.left}px`;
        box.style.top = `${rect.top}px`;
        box.style.width = `${rect.width}px`;
        box.style.height = `${rect.height}px`;

        badge.textContent = labelFor(el, rect);
        badge.style.display = 'block';
        const badgeTop = rect.top >= 28 ? rect.top - 24 : Math.min(window.innerHeight - 26, rect.bottom + 6);
        const badgeLeft = Math.max(6, Math.min(window.innerWidth - 240, rect.left));
        badge.style.left = `${badgeLeft}px`;
        badge.style.top = `${badgeTop}px`;
      }

      function onMouseMove(event) {
        lastMoveX = event.clientX;
        lastMoveY = event.clientY;
        if (pendingMoveRaf) return;
        pendingMoveRaf = requestAnimationFrame(() => {
          pendingMoveRaf = 0;
          const el = document.elementFromPoint(lastMoveX, lastMoveY);
          if (el) highlight(el);
        });
      }

      function onKeyDown(event) {
        if (event.key === 'Escape') {
          event.preventDefault();
          event.stopImmediatePropagation();
          cleanup();
          try {
            window.webkit.messageHandlers.pieInspector.postMessage({ kind: 'pickerCancelled' });
          } catch (_) {}
        }
      }

      function onClick(event) {
        event.preventDefault();
        event.stopImmediatePropagation();
        const el = currentTarget || document.elementFromPoint(event.clientX, event.clientY);
        cleanup();
        if (!el || el.nodeType !== 1) {
          try { window.webkit.messageHandlers.pieInspector.postMessage({ kind: 'pickerCancelled' }); } catch (_) {}
          return;
        }

        const rect = el.getBoundingClientRect();
        const cs = window.getComputedStyle(el);
        const styleKeys = [
          'display', 'position', 'width', 'height', 'color', 'backgroundColor',
          'fontSize', 'fontWeight', 'padding', 'margin', 'borderRadius', 'zIndex'
        ];
        const computedStyles = {};
        for (const key of styleKeys) {
          const val = cs[key];
          if (val && val !== 'none' && val !== 'auto' && val !== '0px' && val !== 'rgba(0, 0, 0, 0)') {
            computedStyles[key] = String(val);
          }
        }

        const pickToken = 'pie-' + Math.random().toString(36).slice(2, 10);
        try { el.setAttribute('data-pie-pick-id', pickToken); } catch (_) {}

        let outerHTML = '';
        try {
          outerHTML = String(el.outerHTML || '').replace(/\s*data-pie-pick-id="[^"]*"/, '');
          if (outerHTML.length > 1500) outerHTML = outerHTML.slice(0, 1499) + '…';
        } catch (_) {}

        const textPreview = String(el.innerText || el.textContent || '').replace(/\s+/g, ' ').trim().slice(0, 300);

        const payload = {
          kind: 'elementPicked',
          pageURL: location.href,
          pageTitle: document.title || '',
          selector: buildSelector(el),
          tagName: el.tagName.toLowerCase(),
          idAttribute: el.id || '',
          classNames: Array.from(el.classList || []).slice(0, 12),
          textPreview,
          outerHTMLSnippet: outerHTML,
          rect: { x: rect.left, y: rect.top, width: rect.width, height: rect.height },
          computedStyles,
          pickToken
        };

        try {
          window.webkit.messageHandlers.pieInspector.postMessage(payload);
        } catch (_) {}
      }

      function cleanup() {
        if (pendingMoveRaf) {
          cancelAnimationFrame(pendingMoveRaf);
          pendingMoveRaf = 0;
        }
        document.removeEventListener('mousemove', onMouseMove, true);
        document.removeEventListener('click', onClick, true);
        document.removeEventListener('keydown', onKeyDown, true);
        if (host.parentNode) host.parentNode.removeChild(host);
        if (document.documentElement) document.documentElement.style.cursor = '';
        delete window.__piePickerCleanup;
      }

      if (document.documentElement) document.documentElement.style.cursor = 'crosshair';
      document.addEventListener('mousemove', onMouseMove, true);
      document.addEventListener('click', onClick, true);
      document.addEventListener('keydown', onKeyDown, true);
      window.__piePickerCleanup = cleanup;
      return true;
    })();
    """#

    static let elementPickerStopJS = #"""
    (() => {
      if (window.__piePickerCleanup) {
        window.__piePickerCleanup();
      }
      return true;
    })();
    """#

    // MARK: - Page-world read-only framework hint lookup

    /// Reads dev-time React Fiber / Vue 3 / Vite source hints from the picked DOM
    /// node in the page world and immediately removes the temporary marker attribute.
    static let frameworkHintLookupJS = #"""
    const el = document.querySelector(`[data-pie-pick-id="${token}"]`);
    if (!el) return null;
    el.removeAttribute('data-pie-pick-id');

    const explicitSource = el.getAttribute('data-insp-path') || el.getAttribute('data-source-loc');
    if (explicitSource) return explicitSource;

    try {
      const fiberKey = Object.keys(el).find(k => k.startsWith('__reactFiber$') || k.startsWith('__reactInternalInstance$'));
      if (fiberKey) {
        let fiber = el[fiberKey];
        let depth = 0;
        let componentName = null;
        let debugSource = null;
        while (fiber && depth < 14) {
          if (!debugSource && fiber._debugSource && fiber._debugSource.fileName) {
            debugSource = `${fiber._debugSource.fileName}:${fiber._debugSource.lineNumber || 1}`;
          }
          if (!componentName && fiber.type && typeof fiber.type !== 'string') {
            const name = fiber.type.displayName || fiber.type.name || (fiber.type.render && fiber.type.render.name);
            if (name && name.length > 1) componentName = name;
          }
          if (componentName && debugSource) break;
          fiber = fiber.return;
          depth++;
        }
        if (componentName && debugSource) return `React <${componentName}> (${debugSource})`;
        if (debugSource) return `React (${debugSource})`;
        if (componentName) return `React <${componentName}>`;
      }
    } catch (_) {}

    try {
      let vueComp = el.__vueParentComponent;
      let depth = 0;
      while (vueComp && depth < 10) {
        const type = vueComp.type || {};
        const name = type.__name || type.name;
        const file = type.__file;
        if (name && file) return `Vue <${name}> (${file})`;
        if (file) return `Vue (${file})`;
        if (name) return `Vue <${name}>`;
        vueComp = vueComp.parent;
        depth++;
      }
    } catch (_) {}

    return null;
    """#

    // MARK: - Selection capture

    static let currentSelectionSnapshotJS = #"""
    const sel = window.getSelection();
    if (!sel || sel.rangeCount === 0) return null;
    const text = String(sel.toString() || '').trim();
    if (!text) return null;
    const rect = sel.getRangeAt(0).getBoundingClientRect();
    return {
      text,
      x: rect.left,
      y: rect.top,
      width: rect.width,
      height: rect.height
    };
    """#

    // MARK: - Isolated-World Phase 3 browser automation (`pie.automation`)

    /// Builds a compact accessibility & interactive element snapshot inside
    /// `pie.automation` isolated world, assigning `@e1..@eN` refs in a world-local
    /// `Map` with zero page DOM mutations.
    static let accessibilitySnapshotJS = #"""
    const limit = typeof maxElements === 'number' && maxElements > 0 ? Math.min(maxElements, 250) : 120;
    const refs = new Map();
    window.__pieAutomationRefs = refs;

    const INTERACTIVE_TAGS = new Set([
      'A', 'BUTTON', 'INPUT', 'TEXTAREA', 'SELECT', 'OPTION', 'SUMMARY', 'DETAILS'
    ]);
    const INTERACTIVE_ROLES = new Set([
      'button', 'link', 'textbox', 'searchbox', 'combobox', 'listbox', 'option',
      'checkbox', 'radio', 'switch', 'tab', 'menuitem', 'slider', 'spinbutton'
    ]);
    const LANDMARK_TAGS = new Set(['H1', 'H2', 'H3', 'H4', 'NAV', 'MAIN', 'HEADER', 'FOOTER', 'FORM', 'DIALOG']);

    function isVisible(el) {
      if (!el || !(el instanceof Element)) return false;
      const style = window.getComputedStyle(el);
      if (!style || style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity || '1') === 0) {
        return false;
      }
      const rect = el.getBoundingClientRect();
      return rect.width >= 1 && rect.height >= 1;
    }

    function clean(str, maxLen = 100) {
      if (!str) return '';
      const s = String(str).replace(/\s+/g, ' ').trim();
      return s.length > maxLen ? s.slice(0, maxLen - 1) + '…' : s;
    }

    function accessibleName(el) {
      const aria = el.getAttribute('aria-label');
      if (aria) return clean(aria);
      const labelledBy = el.getAttribute('aria-labelledby');
      if (labelledBy) {
        const parts = labelledBy.split(/\s+/).map(id => {
          const target = document.getElementById(id);
          return target ? target.textContent : '';
        }).filter(Boolean).join(' ');
        if (parts) return clean(parts);
      }
      if (el.id) {
        try {
          const lbl = document.querySelector(`label[for="${CSS.escape(el.id)}"]`);
          if (lbl && lbl.textContent) return clean(lbl.textContent);
        } catch (_) {}
      }
      const placeholder = el.getAttribute('placeholder');
      if (placeholder) return clean(placeholder);
      const title = el.getAttribute('title');
      if (title) return clean(title);
      const alt = el.getAttribute('alt');
      if (alt) return clean(alt);
      return clean(el.innerText || el.textContent || '');
    }

    function isInteractive(el) {
      if (INTERACTIVE_TAGS.has(el.tagName)) return true;
      const role = (el.getAttribute('role') || '').toLowerCase();
      if (INTERACTIVE_ROLES.has(role)) return true;
      if (el.isContentEditable) return true;
      const tabIndex = el.getAttribute('tabindex');
      if (tabIndex !== null && tabIndex !== '-1') return true;
      return false;
    }

    const items = [];
    const headings = [];
    let counter = 0;

    function walk(root) {
      if (!root) return;
      const walker = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT);
      let node = walker.nextNode();
      while (node) {
        if (node instanceof Element && isVisible(node)) {
          const tag = node.tagName;
          if (/^H[1-4]$/.test(tag) && headings.length < 20) {
            const text = clean(node.innerText || node.textContent || '', 120);
            if (text) headings.push(`${tag.toLowerCase()}: ${text}`);
          }
          if (items.length < limit && isInteractive(node)) {
            counter += 1;
            const ref = `@e${counter}`;
            refs.set(ref, node);
            const role = (node.getAttribute('role') || '').toLowerCase() || tag.toLowerCase();
            const name = accessibleName(node);
            const inputType = tag === 'INPUT' ? (node.getAttribute('type') || 'text').toLowerCase() : '';
            const disabled = node.hasAttribute('disabled') || node.getAttribute('aria-disabled') === 'true';
            let val = '';
            if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT') {
              if (inputType === 'password') {
                val = node.value ? '••••••' : '';
              } else if (inputType === 'checkbox' || inputType === 'radio') {
                val = node.checked ? 'checked' : 'unchecked';
              } else {
                val = clean(node.value || '', 60);
              }
            }
            const href = tag === 'A' ? clean(node.getAttribute('href') || '', 80) : '';
            items.push({
              ref,
              role: inputType ? `${role}[${inputType}]` : role,
              name,
              value: val,
              href,
              disabled
            });
          } else if (LANDMARK_TAGS.has(tag) && items.length < limit && tag === 'DIALOG' && node.hasAttribute('open')) {
            headings.push(`dialog: ${accessibleName(node) || 'open dialog'}`);
          }
          if (node.shadowRoot) {
            walk(node.shadowRoot);
          }
        }
        node = walker.nextNode();
      }
    }

    walk(document.body || document.documentElement);
    const bodyText = clean((document.body && document.body.innerText) || '', 1200);

    return {
      url: location.href,
      title: document.title || '',
      viewportWidth: window.innerWidth || 0,
      viewportHeight: window.innerHeight || 0,
      refCount: items.length,
      headings,
      elements: items,
      textPreview: bodyText
    };
    """#

    static let clickElementJS = #"""
    function resolveTarget(ref, selector) {
      if (ref) {
        const normalized = ref.startsWith('@') ? ref : `@${ref}`;
        const refs = window.__pieAutomationRefs;
        if (!refs || !refs.has(normalized)) {
          return { error: `Element ref ${normalized} not found. Call browser_snapshot first to refresh refs.` };
        }
        const el = refs.get(normalized);
        if (!el || !el.isConnected) {
          return { error: `Element ref ${normalized} is no longer attached to the DOM. Call browser_snapshot to refresh.` };
        }
        return { el };
      }
      if (selector) {
        try {
          const el = document.querySelector(selector);
          if (!el) return { error: `No element matched selector: ${selector}` };
          return { el };
        } catch (err) {
          return { error: `Invalid CSS selector: ${err.message || err}` };
        }
      }
      return { error: 'Missing ref or selector.' };
    }

    const found = resolveTarget(ref, selector);
    if (found.error) return { ok: false, error: found.error };
    const el = found.el;
    try {
      el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
    } catch (_) {}
    if (typeof el.focus === 'function') {
      try { el.focus(); } catch (_) {}
    }
    const rect = el.getBoundingClientRect();
    const cx = rect.left + rect.width / 2;
    const cy = rect.top + rect.height / 2;
    const opts = { bubbles: true, cancelable: true, view: window, clientX: cx, clientY: cy };
    try { el.dispatchEvent(new PointerEvent('pointerdown', opts)); } catch (_) {}
    try { el.dispatchEvent(new MouseEvent('mousedown', opts)); } catch (_) {}
    try { el.dispatchEvent(new PointerEvent('pointerup', opts)); } catch (_) {}
    try { el.dispatchEvent(new MouseEvent('mouseup', opts)); } catch (_) {}
    if (typeof el.click === 'function') {
      el.click();
    } else {
      el.dispatchEvent(new MouseEvent('click', opts));
    }
    const label = String(el.getAttribute('aria-label') || el.innerText || el.textContent || el.value || '').replace(/\s+/g, ' ').trim().slice(0, 80);
    return {
      ok: true,
      tag: el.tagName.toLowerCase(),
      label,
      url: location.href,
      title: document.title || ''
    };
    """#

    static let typeElementJS = #"""
    function resolveTarget(ref, selector) {
      if (ref) {
        const normalized = ref.startsWith('@') ? ref : `@${ref}`;
        const refs = window.__pieAutomationRefs;
        if (!refs || !refs.has(normalized)) {
          return { error: `Element ref ${normalized} not found. Call browser_snapshot first to refresh refs.` };
        }
        const el = refs.get(normalized);
        if (!el || !el.isConnected) {
          return { error: `Element ref ${normalized} is no longer attached to the DOM. Call browser_snapshot to refresh.` };
        }
        return { el };
      }
      if (selector) {
        try {
          const el = document.querySelector(selector);
          if (!el) return { error: `No element matched selector: ${selector}` };
          return { el };
        } catch (err) {
          return { error: `Invalid CSS selector: ${err.message || err}` };
        }
      }
      return { error: 'Missing ref or selector.' };
    }

    const found = resolveTarget(ref, selector);
    if (found.error) return { ok: false, error: found.error };
    const el = found.el;
    try {
      el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
    } catch (_) {}
    if (typeof el.focus === 'function') {
      try { el.focus(); } catch (_) {}
    }

    const tag = el.tagName;
    if (tag === 'INPUT' || tag === 'TEXTAREA') {
      const proto = tag === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
      const descriptor = Object.getOwnPropertyDescriptor(proto, 'value');
      const nextValue = clear ? text : (String(el.value || '') + text);
      if (descriptor && typeof descriptor.set === 'function') {
        try {
          descriptor.set.call(el, nextValue);
        } catch (_) {
          el.value = nextValue;
        }
      } else {
        el.value = nextValue;
      }
      el.dispatchEvent(new Event('input', { bubbles: true }));
      el.dispatchEvent(new Event('change', { bubbles: true }));
    } else if (tag === 'SELECT') {
      el.value = text;
      el.dispatchEvent(new Event('change', { bubbles: true }));
    } else if (el.isContentEditable) {
      el.textContent = clear ? text : ((el.textContent || '') + text);
      el.dispatchEvent(new Event('input', { bubbles: true }));
    } else {
      return { ok: false, error: `Element <${tag.toLowerCase()}> is not editable.` };
    }

    if (submit) {
      el.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', code: 'Enter', keyCode: 13, bubbles: true, cancelable: true }));
      el.dispatchEvent(new KeyboardEvent('keypress', { key: 'Enter', code: 'Enter', keyCode: 13, bubbles: true, cancelable: true }));
      el.dispatchEvent(new KeyboardEvent('keyup', { key: 'Enter', code: 'Enter', keyCode: 13, bubbles: true, cancelable: true }));
      if (el.form && typeof el.form.requestSubmit === 'function') {
        try { el.form.requestSubmit(); } catch (_) {}
      }
    }

    const label = String(el.getAttribute('aria-label') || el.getAttribute('placeholder') || el.name || '').trim().slice(0, 80);
    return {
      ok: true,
      tag: tag.toLowerCase(),
      label,
      valueLength: String(el.value || el.textContent || '').length
    };
    """#
}
