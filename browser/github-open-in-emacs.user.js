// ==UserScript==
// @name         GitHub: Open in Emacs
// @namespace    https://github.com/kidd/org-protocol-github-lines
// @version      2.0.0
// @description  Add an "Open in Emacs" button next to Cancel/Comment in GitHub diff comment boxes. It opens that file and line in Emacs through org-protocol.
// @author       Raimon Grau
// @homepageURL  https://github.com/kidd/org-protocol-github-lines
// @match        https://github.com/*
// @grant        none
// @run-at       document-idle
// @license      GPL-3.0-or-later
// ==/UserScript==

// GitHub is a single page app, so the script runs on every github.com page and
// watches the DOM for comment boxes that open inside a diff.  Two diff UIs exist:
//
// - Classic (server rendered, .js-diff-table): the comment form is
//   form.js-inline-comment-form, with hidden inputs path/line/side.
// - React (new "Files changed", commits): the comment box lives inside
//   td[data-diff-cell="text"][data-line-number][data-diff-side], inside
//   table[data-diff-anchor="diff-<sha256 of the path>"].  The path is not in
//   the DOM as an attribute, so candidates are hashed until one matches.

(function () {
  'use strict';

  const DEBUG = false;
  const MARK = 'data-open-in-emacs';
  const LABEL = 'Open in Emacs';

  const log = (...args) => DEBUG && console.log('[open-in-emacs]', ...args);

  // --- org-protocol link ----------------------------------------------------

  function repoFromUrl() {
    const [, owner, name] = location.pathname.split('/');
    return owner && name ? `${owner}/${name}` : null;
  }

  // org-protocol only decodes %XX, so encodeURIComponent (not URLSearchParams,
  // which turns spaces into "+").
  function orgProtocolUrl({ repo, file, line, side }) {
    const params = { repo, file, line, side };
    const query = Object.entries(params)
      .filter(([, v]) => v !== undefined && v !== null && v !== '')
      .map(([k, v]) => `${k}=${encodeURIComponent(v)}`)
      .join('&');
    return `org-protocol://github-lines?${query}`;
  }

  // --- locating file and line -------------------------------------------------

  const cleanPath = (s) => (s || '').replace(/[​-‏⁦-⁩]/g, '').trim();

  async function sha256(text) {
    const buf = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text));
    return Array.from(new Uint8Array(buf), (b) => b.toString(16).padStart(2, '0')).join('');
  }

  function collectJsonPaths(node, out, depth = 0) {
    if (!node || typeof node !== 'object' || depth > 40) return;
    for (const [k, v] of Object.entries(node)) {
      if (typeof v === 'string' && /^(path|filePath|newPath|oldPath|new_path|old_path)$/.test(k)) {
        out.add(cleanPath(v));
      } else if (typeof v === 'object') {
        collectJsonPaths(v, out, depth + 1);
      }
    }
  }

  function candidatePaths(anchor) {
    const out = new Set();
    const add = (p) => {
      p = cleanPath(p);
      if (p && p.length < 4096 && !p.includes('\n')) out.add(p);
    };
    // The file header links to its own anchor and shows the path as its text.
    document.querySelectorAll(`a[href$="#${anchor}"]`).forEach((a) => add(a.textContent));
    document.querySelectorAll('[data-file-path]').forEach((e) => add(e.getAttribute('data-file-path')));
    document.querySelectorAll('[data-tagsearch-path]').forEach((e) => add(e.getAttribute('data-tagsearch-path')));
    document.querySelectorAll('[data-path]').forEach((e) => add(e.getAttribute('data-path')));
    // React pages ship their initial data as JSON, which includes every diff path.
    document
      .querySelectorAll('script[type="application/json"][data-target$="embeddedData"]')
      .forEach((s) => {
        try {
          collectJsonPaths(JSON.parse(s.textContent), out);
        } catch (_) {
          /* not our data */
        }
      });
    return out;
  }

  const anchorToPath = new Map();

  async function pathForAnchor(anchor) {
    if (anchorToPath.has(anchor)) return anchorToPath.get(anchor);
    const wanted = anchor.replace(/^diff-/, '');
    for (const path of candidatePaths(anchor)) {
      if ((await sha256(path)) === wanted) {
        anchorToPath.set(anchor, path);
        return path;
      }
    }
    return null;
  }

  function classicLocation(box) {
    const form = box.closest('form.js-inline-comment-form');
    const field = (name) => form?.elements.namedItem(name)?.value || null;
    let file = field('path');
    let line = field('line');
    let side = field('side');
    // Replies in an existing thread have no path/line inputs: read the row above.
    if (!file) file = box.closest('[data-tagsearch-path]')?.getAttribute('data-tagsearch-path');
    if (!line) {
      const row = box.closest('tr.inline-comments')?.previousElementSibling;
      const nums = row ? row.querySelectorAll('td[data-line-number]') : [];
      const last = nums[nums.length - 1];
      if (last) {
        line = last.getAttribute('data-line-number');
        side = /L\d+$/.test(last.id) ? 'left' : 'right';
      }
    }
    return file ? { file, line, side } : null;
  }

  // "Comment on line R28" / "Comment on lines R10 to R12" thread headers.
  function lineFromHeading(box) {
    for (let n = box; n && n !== document.body; n = n.parentElement) {
      const h = n.querySelector('h2, h3');
      const m = h?.textContent.match(/Comment on lines?\s+(?:[LR]\d+\s+to\s+)?([LR])(\d+)/);
      if (m) return { line: m[2], side: m[1] === 'L' ? 'left' : 'right' };
      if (n.matches('td, table')) break;
    }
    return null;
  }

  async function reactLocation(box) {
    const cell = box.closest('td[data-diff-cell][data-line-number]');
    const table = box.closest('table[data-diff-anchor]');
    const anchor =
      table?.getAttribute('data-diff-anchor') ||
      (cell?.getAttribute('data-line-anchor') || '').replace(/[LR]\d+$/, '');
    if (!/^diff-[0-9a-f]{64}$/.test(anchor)) return null;
    let line = cell?.getAttribute('data-line-number');
    let side = cell?.getAttribute('data-diff-side');
    if (!line) ({ line, side } = lineFromHeading(box) || {});
    const file = await pathForAnchor(anchor);
    return file ? { file, line, side } : null;
  }

  async function locate(box) {
    const loc = (await classicLocation(box)) || (await reactLocation(box));
    const repo = repoFromUrl();
    return loc && repo ? { repo, ...loc } : null;
  }

  // --- the button ---------------------------------------------------------------

  function isDiffCommentBox(textarea) {
    return !!textarea.closest(
      'form.js-inline-comment-form, .js-inline-comments-container, table[data-diff-anchor], td[data-diff-cell]'
    );
  }

  function findCancelButton(textarea) {
    for (let n = textarea.parentElement; n && n !== document.body; n = n.parentElement) {
      const cancel = Array.from(n.querySelectorAll('button')).find(
        (b) => b.textContent.trim() === 'Cancel' && !b.hasAttribute(MARK)
      );
      if (cancel) return cancel;
      if (n.matches('form, td, table')) return null;
    }
    return null;
  }

  // Copy Cancel so the button looks native (Primer styles depend on
  // data-variant/data-size), but drop anything GitHub hooks behaviour onto.
  function makeButton(cancel) {
    const btn = cancel.cloneNode(true);
    btn.setAttribute(MARK, '');
    btn.type = 'button';
    btn.className = Array.from(btn.classList).filter((c) => !c.startsWith('js-')).join(' ');
    for (const el of [btn, ...btn.querySelectorAll('*')]) {
      for (const { name } of Array.from(el.attributes)) {
        if (/^(id|name|value|form|disabled|data-hotkey|data-telemetry.*|data-action|data-target|data-close-dialog.*|aria-.*)$/.test(name)) {
          el.removeAttribute(name);
        }
      }
    }
    const walker = document.createTreeWalker(btn, NodeFilter.SHOW_TEXT);
    for (let t = walker.nextNode(); t; t = walker.nextNode()) {
      if (t.nodeValue.trim() === 'Cancel') t.nodeValue = t.nodeValue.replace('Cancel', LABEL);
    }
    btn.title = 'Open this file and line in Emacs (org-protocol)';
    return btn;
  }

  function addButton(textarea) {
    if (!isDiffCommentBox(textarea)) return;
    const cancel = findCancelButton(textarea);
    if (!cancel || cancel.parentElement.querySelector(`[${MARK}]`)) return;

    const btn = makeButton(cancel);
    let url = null;
    // Resolve now, so the click can navigate synchronously and Chrome
    // sees it as a user gesture.
    const resolving = locate(textarea).then((loc) => {
      log('location', loc);
      url = loc ? orgProtocolUrl(loc) : null;
      btn.title = url ? `${LABEL}: ${loc.file}${loc.line ? ':' + loc.line : ''}` : `${LABEL}: could not find file/line`;
      return url;
    });

    btn.addEventListener('click', async (e) => {
      e.preventDefault();
      e.stopPropagation();
      const target = url || (await resolving);
      if (target) window.location.href = target;
      else console.warn('[open-in-emacs] could not work out file/line for this comment box', textarea);
    });

    cancel.parentElement.insertBefore(btn, cancel);
  }

  function scan() {
    document.querySelectorAll('textarea').forEach(addButton);
  }

  let scheduled = false;
  new MutationObserver(() => {
    if (scheduled) return;
    scheduled = true;
    requestAnimationFrame(() => {
      scheduled = false;
      scan();
    });
  }).observe(document.body, { childList: true, subtree: true });

  scan();
})();
