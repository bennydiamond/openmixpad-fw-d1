/* The web console's translator (docs/architecture/localisation_design.md, section 6).
 *
 * The page keeps its English at its source. This script asks the device which language the console speaks (GET /api/locale),
 * fetches the table for it (GET /api/i18n/web/<language>: the page's English texts, by their own words, to their translation)
 * and swaps the text in place: at load, and again whenever the page changes, so the dialogs and toasts the page builds are
 * translated too. A text with a value in it is a template: "{0} components installed" matches "12 components installed".
 * English is the page's own language: nothing is fetched and nothing is changed. A text with no entry stays English.
 *
 * tests/e2e_i18n lists what is still English in another language, and tools/i18n/web_strings.py checks the table against the page. */
(function () {
  'use strict';

  var ATTRS = ['title', 'placeholder', 'aria-label', 'alt'];
  var SKIP = { SCRIPT: 1, STYLE: 1, TEXTAREA: 1 };
  var exact = new Map();
  var templates = [];
  var observer = null;

  var I18N = (window.I18N = {
    language: 'en',
    locale: null, // what GET /api/locale said
    ready: null,
    // The translation of an English text of the page (or the text itself when there is none).
    t: function (text, values) {
      var out = translate(String(text));
      if (values) out = out.replace(/\{(\w+)\}/g, function (m, k) { return values[k] !== undefined ? values[k] : m; });
      return out;
    },
    // The texts of the page that were looked up and not found, for the browser test.
    missed: new Set(),
  });

  function norm(s) {
    return s.replace(/\s+/g, ' ').trim();
  }

  function escapeRe(s) {
    return s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  }

  function build(strings) {
    exact = new Map();
    templates = [];
    Object.keys(strings).forEach(function (key) {
      var value = strings[key];
      if (/\{\d+\}/.test(key)) {
        // a template: {0}, {1}... stand for any text
        var source = escapeRe(key).replace(/\\\{(\d+)\\\}/g, '(.+?)');
        templates.push({ re: new RegExp('^' + source + '$'), to: value, length: key.length });
      } else {
        exact.set(key, value);
      }
    });
    templates.sort(function (a, b) { return b.length - a.length; });
  }

  function translate(text, inUnit) {
    var core = norm(text);
    if (!core) return text;
    var out = lookup(core);
    if (out === undefined) {
      if (!inUnit && /[A-Za-z]{2,}/.test(core)) I18N.missed.add(core);
      return text;
    }
    var lead = text.match(/^\s*/)[0];
    var trail = text.match(/\s*$/)[0];
    return lead + out + trail;
  }

  // A translation unit is a text, or an element that mixes text with inline markup: its whole content is the text, with the
  // inline elements written as <b>..</b> (their attributes are not part of it), so a sentence is translated as a sentence.
  // Only simple inline elements count: no id (the page updates those by id) and no event handler, and text only inside.
  var INLINE = { B: 1, STRONG: 1, I: 1, EM: 1, CODE: 1, KBD: 1, SMALL: 1, SUP: 1, SUB: 1, U: 1, BR: 1, SPAN: 1, A: 1 };

  function simpleInline(el) {
    if (!INLINE[el.nodeName] || el.hasAttribute('id')) return false;
    for (var i = 0; i < el.attributes.length; i++) if (el.attributes[i].name.indexOf('on') === 0) return false;
    for (var c = el.firstChild; c; c = c.nextSibling) if (c.nodeType !== 3 && c.nodeType !== 8) return false;
    return true;
  }

  // The unit of an element that mixes text with inline markup, or null.
  function unitOf(el) {
    var hasInline = false;
    var hasText = false;
    var out = '';
    for (var c = el.firstChild; c; c = c.nextSibling) {
      if (c.nodeType === 3) {
        out += c.nodeValue;
        if (/\S/.test(c.nodeValue)) hasText = true;
      } else if (c.nodeType === 1 && simpleInline(c)) {
        hasInline = true;
        var tag = c.nodeName.toLowerCase();
        out += tag === 'br' ? '<br>' : '<' + tag + '>' + c.textContent + '</' + tag + '>';
      } else if (c.nodeType !== 8) {
        return null;
      }
    }
    return hasInline && hasText ? norm(out) : null;
  }

  // Rebuild an element from the translation of its unit, keeping its inline elements (and their attributes) in order.
  function applyUnit(el, text) {
    var inline = Array.prototype.slice.call(el.children);
    var tokens = [];
    var re = /<br>|<(\w+)>([^<]*)<\/\1>/g;
    var last = 0;
    var m;
    while ((m = re.exec(text))) {
      if (m.index > last) tokens.push({ text: text.slice(last, m.index) });
      tokens.push(m[0] === '<br>' ? { tag: 'br' } : { tag: m[1], text: m[2] });
      last = re.lastIndex;
    }
    if (last < text.length) tokens.push({ text: text.slice(last) });
    var tags = tokens.filter(function (t) { return t.tag; });
    if (tags.length !== inline.length) return false;
    for (var i = 0; i < tags.length; i++) if (tags[i].tag !== inline[i].nodeName.toLowerCase()) return false;
    var nodes = [];
    var k = 0;
    tokens.forEach(function (t) {
      if (t.tag) {
        var e = inline[k++];
        if (t.tag !== 'br') e.textContent = t.text;
        nodes.push(e);
      } else {
        nodes.push(document.createTextNode(t.text));
      }
    });
    el.replaceChildren.apply(el, nodes);
    return true;
  }

  function lookup(core) {
    var out = exact.get(core);
    if (out !== undefined) return out;
    for (var i = 0; i < templates.length; i++) {
      var m = templates[i].re.exec(core);
      // a value that is itself one of the page's texts ("Home Assistant is connected now." in "{0} Instance id: {1}") is translated too
      if (m) return templates[i].to.replace(/\{(\d+)\}/g, function (_, n) { var v = m[+n + 1]; var t = exact.get(v); return t !== undefined ? t : v; });
    }
    return undefined;
  }

  function node(n, inUnit) {
    if (n.nodeType === 3) {
      var p = n.parentNode;
      if (p && SKIP[p.nodeName]) return;
      var v = n.nodeValue;
      if (n.__done === v) return;
      var t = translate(v, inUnit);
      if (t !== v) {
        n.nodeValue = t;
        n.__done = t;
      }
    } else if (n.nodeType === 1) {
      if (SKIP[n.nodeName]) return;
      attrs(n);
      var u = unitOf(n);
      if (u !== null) {
        if (n.__done === u) return;
        var tr = lookup(u);
        if (tr !== undefined && applyUnit(n, tr)) {
          n.__done = unitOf(n);
          return;
        }
        if (tr === undefined && /[A-Za-z]{2,}/.test(u)) I18N.missed.add(u);
        inUnit = true; // the pieces of an untranslated unit are not reported on their own
      }
      for (var c = n.firstChild; c; c = c.nextSibling) node(c, inUnit);
    }
  }

  // Every unit of a subtree, as the translator would look it up (for the tools that check the page against its tables).
  I18N.units = function (root) {
    var found = new Set();
    (function walk(n) {
      if (n.nodeType === 3) {
        var p = n.parentNode;
        if (p && SKIP[p.nodeName]) return;
        var t = norm(n.nodeValue);
        if (/[A-Za-z]{2,}/.test(t) && !/^[\W\d_]*$/.test(t)) found.add(t);
      } else if (n.nodeType === 1) {
        if (SKIP[n.nodeName]) return;
        ATTRS.forEach(function (a) {
          if (n.hasAttribute(a)) {
            var v = norm(n.getAttribute(a));
            if (/[A-Za-z]{2,}/.test(v) && !/^[\W\d_]*$/.test(v)) found.add(v);
          }
        });
        var u = unitOf(n);
        if (u !== null) {
          if (/[A-Za-z]{2,}/.test(u) && !/^[\W\d_]*$/.test(u)) found.add(u);
          return;
        }
        for (var c = n.firstChild; c; c = c.nextSibling) walk(c);
      }
    })(root);
    return Array.from(found).sort();
  };

  function attrs(el) {
    for (var i = 0; i < ATTRS.length; i++) {
      var a = ATTRS[i];
      if (el.hasAttribute && el.hasAttribute(a)) {
        var v = el.getAttribute(a);
        var t = translate(v);
        if (t !== v) el.setAttribute(a, t);
      }
    }
  }

  function start() {
    node(document.documentElement);
    observer = new MutationObserver(function (records) {
      records.forEach(function (r) {
        if (r.type === 'childList') {
          for (var i = 0; i < r.addedNodes.length; i++) node(r.addedNodes[i]);
        } else if (r.type === 'characterData') {
          node(r.target);
        } else if (r.type === 'attributes') {
          attrs(r.target);
        }
      });
      observer.takeRecords(); // what this script just changed is not the page's news
    });
    observer.observe(document.documentElement, {
      childList: true,
      subtree: true,
      characterData: true,
      attributes: true,
      attributeFilter: ATTRS,
    });
    ['alert', 'confirm', 'prompt'].forEach(function (f) {
      var original = window[f].bind(window);
      window[f] = function (message) {
        var rest = Array.prototype.slice.call(arguments, 1);
        return original.apply(null, [translate(String(message))].concat(rest));
      };
    });
  }

  function load() {
    return fetch('/api/locale', { cache: 'no-store' })
      .then(function (r) { return r.json(); })
      .then(function (locale) {
        I18N.locale = locale;
        I18N.language = (locale.web && locale.web.language) || 'en';
        document.documentElement.setAttribute('lang', I18N.language);
        if (I18N.language === 'en') return;
        return fetch('/api/i18n/web/' + encodeURIComponent(I18N.language), { cache: 'no-cache' })
          .then(function (r) { return r.json(); })
          .then(function (table) {
            build(table.strings || {});
            if (document.readyState === 'loading') {
              return new Promise(function (resolve) {
                document.addEventListener('DOMContentLoaded', function () { start(); resolve(); });
              });
            }
            start();
          });
      })
      .catch(function () { /* no table: the page stays English */ });
  }

  I18N.ready = load();
})();
