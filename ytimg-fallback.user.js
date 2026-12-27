// ==UserScript==
// @name         YouTube thumbnails fallback: i.ytimg.com -> i1.ytimg.com
// @namespace    https://github.com/TeaPirat/zapret-ytimg-fix
// @version      1.0.0
// @description  Use only when YouTube thumbnails stay blank and "ytimg-fix.bat check" says: "i1/i4/i9.ytimg.com work, but i.ytimg.com is still cut by ISP DPI (SNI block)". Rewrites thumbnail URLs from i.ytimg.com to sibling hosts (i1/i4/i9.ytimg.com) that serve byte-identical images. Needs Tampermonkey or Violentmonkey.
// @match        https://www.youtube.com/*
// @match        https://m.youtube.com/*
// @run-at       document-start
// @grant        none
// @noframes
// ==/UserScript==

(function () {
  'use strict';

  var FROM = 'i.ytimg.com';
  // Sibling hosts serve the same /vi/ images. Reorder if one of them is also blocked by your ISP.
  var TO = ['i1.ytimg.com', 'i4.ytimg.com', 'i9.ytimg.com'];
  var target = TO[0];

  // "i.ytimg.com" only as a hostname: not preceded by a letter/digit/dot/dash, followed by a delimiter or the end.
  var re = /(^|[^a-z0-9.-])i\.ytimg\.com(?=[/"'\s#?)&\\]|$)/g;

  function rewrite(value) {
    if (!value || value.indexOf(FROM) === -1) return value;
    return value.replace(re, function (match, prefix) { return prefix + target; });
  }

  var ATTRS = ['src', 'srcset', 'imagesrcset', 'poster', 'data-src', 'data-thumb', 'data-thumb-action', 'data-url', 'style', 'content'];
  var SELECTOR = 'img, [srcset], [imagesrcset], [poster], [data-src], [data-thumb], [data-thumb-action], [data-url], [style]';

  function fixElement(el) {
    if (!el || !el.getAttribute || !el.setAttribute) return;
    for (var i = 0; i < ATTRS.length; i++) {
      var name = ATTRS[i];
      var value = el.getAttribute(name);
      if (value === null || value === undefined || value.indexOf(FROM) === -1) continue;
      var fixed = rewrite(value);
      if (fixed !== value) {
        try { el.setAttribute(name, fixed); } catch (e) { /* read-only attribute */ }
      }
    }
  }

  function fixTree(root) {
    if (!root || root.nodeType !== 1) return;
    fixElement(root);
    if (!root.querySelectorAll) return;
    var list = root.querySelectorAll(SELECTOR);
    for (var i = 0; i < list.length; i++) fixElement(list[i]);
  }

  var observer = new MutationObserver(function (mutations) {
    for (var i = 0; i < mutations.length; i++) {
      var m = mutations[i];
      if (m.type === 'attributes') {
        fixElement(m.target);
        continue;
      }
      for (var j = 0; j < m.addedNodes.length; j++) fixTree(m.addedNodes[j]);
    }
  });

  function start() {
    observer.observe(document.documentElement, {
      subtree: true,
      childList: true,
      attributes: true,
      attributeFilter: ATTRS
    });
    fixTree(document.documentElement);
  }

  // Network-level rewrite for thumbnails the player fetches by URL (hover previews, seekbar).
  try {
    var rawFetch = window.fetch;
    if (typeof rawFetch === 'function') {
      window.fetch = function (input, init) {
        try {
          if (typeof input === 'string') {
            input = rewrite(input);
          } else if (input && typeof input.url === 'string') {
            input = new Request(rewrite(input.url), input);
          }
        } catch (e) { /* keep the original request */ }
        return rawFetch.call(this, input, init);
      };
    }
    var proto = XMLHttpRequest.prototype;
    var rawOpen = proto.open;
    if (typeof rawOpen === 'function') {
      proto.open = function () {
        var args = Array.prototype.slice.call(arguments);
        if (typeof args[1] === 'string') args[1] = rewrite(args[1]);
        return rawOpen.apply(this, args);
      };
    }
  } catch (e) { /* hooks are optional */ }

  if (document.documentElement) {
    start();
  } else {
    document.addEventListener('DOMContentLoaded', start);
  }

  // Test hook for Node.js unit tests only (browsers have no "module", so this is ignored there).
  if (typeof module === 'object' && module && typeof module.exports === 'object') {
    module.exports = { rewrite: rewrite };
  }
})();
