// Clean epub.js bridge — all page navigation driven by Dart.
// No custom swipe detection. No rendition method overrides.
// snap: false — epub.js does NOT handle any gestures.

var book = ePub();
var rendition;
var displayed;
var chapters = [];
var hasSelection = false;
var currentMargins = { horizontal: 28, vertical: 28 };
var _lineSpacingFactor = 1.0;
var _pageFormat = {
  enabled: false,
  charactersPerLine: 40,
  linesPerPage: 18,
  indentCharacters: 1
};
var _imageContrast = 1.0;
var _imageGamma = 1.0;
var _lineSpacingOriginals = new WeakMap();
var _lastTappedBlock = null;       // block element from last getTextAtPoint
var _lastTappedDoc = null;         // document from last getTextAtPoint
var _currentWordHighlightCfi = null; // CFI of current word highlight
var _highlightPressTs = 0;           // When a long press last opened a highlight
var _disableLinks = false;           // When true, links trigger dictionary instead of navigating
var _expandEpubImages = true;         // Fill the page with small image-only sections
var _overlayHiddenImages = new Map();
var _furiganaMode = 'book';          // 'hide' | 'book' | 'all' | 'aboveLevel' | 'wanikani'
var _furiganaProcessedDocs = new WeakSet(); // iframe documents already processed
var _originalSvgImageViewBoxes = new WeakMap();
// Scroll view: each chapter is one strip scrolled natively (epub.js
// 'scrolled' flow) instead of pages. Set by loadBook from its flow argument.
var _scrollView = false;
var _autoScrollTimer = null;
var _autoScrollEnabled = false;
var _pageTurnAnimation = 'current';
var _pageTurnAnimationPending = false;
var _pageTurnAnimationSign = 1;
var _scrollCountedEnd = null;
var _pageCharsRequestId = 0;
var _displayedProgressSeekToken = 0;
var _displayedProgressSeekRequest = null;
var _displayedProgressSeekWorkerRunning = false;
// When true, epub.js patches in epub.js will override the detected
// writing-mode to horizontal-tb, forcing horizontal pagination.
// Set as a window global so epub.js code can read it.
window._forceHorizontalAxis = false;
// Number of stacked text blocks per page for vertical writing modes
// (1 = full-height lines, 2 = top/bottom split). Read by the epub.js
// [MEKURU PATCH] in Contents.columns().
window._verticalBlockCount = 1;

// ── Document language ────────────────────────────────────────────────

// Chinese and Japanese fonts draw some shared Han characters differently
// (直, 骨, 角). The WebView picks the face from the document language, and a
// section that declares none follows the system locale, which on an English
// device means the Chinese glyphs. Screen readers also pick their voice from
// it. Such a section gets the book's language, else Japanese; a declared one
// is kept, so a Chinese book stays Chinese. Done before epub.js serializes the
// section into the iframe, so the first layout already uses the right fonts.
// Attributes only: the node tree, and so every CFI, is unchanged.
function tagSectionLanguage(doc) {
  var root = doc.documentElement;
  if (root.getAttribute('lang') || root.getAttribute('xml:lang')) return;
  var metadata = book.packaging && book.packaging.metadata;
  root.setAttribute('lang', (metadata && metadata.language) || 'ja');
}

book.spine.hooks.content.register(tagSectionLanguage);

function callDart(name) {
  var args = Array.prototype.slice.call(arguments, 1);
  try {
    window.flutter_inappwebview.callHandler(name, ...args);
  } catch (e) {
    console.error('callDart error (' + name + '):', e);
  }
}

// Page-turn keys pressed while the page itself has keyboard focus, which on
// iOS it takes after a tap into the text (Flutter sees keys first
// otherwise). Dart turns the page, so the WebView must not scroll instead.
var PAGE_TURN_KEYS = ['ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown', 'PageUp', 'PageDown', ' '];

function forwardPageTurnKey(e) {
  if (PAGE_TURN_KEYS.indexOf(e.key) === -1) return;
  e.preventDefault();
  callDart('pageKey', e.key, e.shiftKey);
}

document.addEventListener('keydown', forwardPageTurnKey);

function callDartAsync(name) {
  var args = Array.prototype.slice.call(arguments, 1);
  try {
    return Promise.resolve(
      window.flutter_inappwebview.callHandler(name, ...args)
    );
  } catch (e) {
    console.error('callDartAsync error (' + name + '):', e);
    return Promise.reject(e);
  }
}

// ── Book loading ──────────────────────────────────────────────────────

// The book bytes arrive from Dart in bounded base64 chunks (a single
// evaluateJavascript call with the whole book inlined OOMs on large
// EPUBs): beginEpubTransfer(totalBytes) preallocates the buffer,
// appendEpubChunk() decodes into it, then loadBook() consumes it.
var _epubBuf = null;
var _epubOffset = 0;

function beginEpubTransfer(totalBytes) {
  _epubBuf = new Uint8Array(totalBytes);
  _epubOffset = 0;
}

// Decodes one base64 chunk into buf at offset; returns the next offset.
function _decodeInto(buf, offset, base64) {
  var bin = atob(base64);
  for (var i = 0; i < bin.length; i++) buf[offset++] = bin.charCodeAt(i);
  return offset;
}

function appendEpubChunk(base64) {
  _epubOffset = _decodeInto(_epubBuf, _epubOffset, base64);
}

// A font the user added arrives the same way, before loadBook() or while a
// book is open: beginFontTransfer() + appendFontChunk(). Every chapter
// registers it under _userFontFamily (a new name per transfer, so two added
// fonts never collide); the theme CSS names that family.
var _userFontBuf = null;
var _userFontOffset = 0;
var _userFontFamily = null;

function beginFontTransfer(totalBytes, family) {
  _userFontBuf = new Uint8Array(totalBytes);
  _userFontOffset = 0;
  _userFontFamily = family;
}

function appendFontChunk(base64) {
  _userFontOffset = _decodeInto(_userFontBuf, _userFontOffset, base64);
}

// Back to a built-in font: later chapters stop parsing the added one, and
// the chapters on screen let go of it.
function clearUserFont() {
  _userFontBuf = null;
  _userFontFamily = null;
  var docs = _renderedIframeDocs();
  for (var i = 0; i < docs.length; i++) _dropUserFonts(docs[i]);
}

// One added font per chapter: each is a full copy of the font in memory.
function _dropUserFonts(doc) {
  if (!doc || !doc._mekuruUserFace) return;
  doc.fonts.delete(doc._mekuruUserFace);
  doc._mekuruUserFace = null;
}

// Names the family, so Dart can ignore a late failure of a replaced font.
function _reportUserFontFailed(family) {
  callDart('userFontFailed', family);
}

// Built with the chapter's own FontFace: a FontFace belongs to the window
// that made it, and each chapter is its own iframe.
function _registerUserFont(win, doc) {
  if (!_userFontBuf || !win || !win.FontFace || !doc || !doc.fonts) return;
  var family = _userFontFamily;
  _dropUserFonts(doc);
  try {
    var face = new win.FontFace(family, _userFontBuf);
    doc.fonts.add(face);
    doc._mekuruUserFace = face;
    face.loaded.then(null, function (e) {
      console.log('[EPUB_BRIDGE] user font failed to load: ' + e);
      _reportUserFontFailed(family);
    });
  } catch (e) {
    console.log('[EPUB_BRIDGE] user font rejected: ' + e);
    _reportUserFontFailed(family);
  }
}

// After a transfer while a book is open: the chapters already on screen.
function applyUserFont() {
  var docs = _renderedIframeDocs();
  for (var i = 0; i < docs.length; i++) _registerUserFont(docs[i].defaultView, docs[i]);
}

function _linearSpineItems() {
  var spineItems = book && book.spine && book.spine.spineItems || [];
  var items = spineItems.filter(function (item) {
    return item.href && item.linear;
  });
  return items.length ? items : spineItems.filter(function (item) {
    return !!item.href;
  });
}

function _spinePositionForLocation(start) {
  var items = _linearSpineItems();
  var index = items.findIndex(function (item) {
    return (typeof start.index === 'number' && item.index === start.index) ||
      (start.href && item.href === start.href);
  });
  return index < 0 ? null : { index: index, count: items.length };
}

// Text-derived locations can be sparse for generated web-novel EPUBs and are
// unavailable for image-only items. Use the displayed spine page for a stable
// progress value that matches the page seek mapping below.
function progressForLocation(location) {
  var start = location && location.start;
  if (!start) return 0;

  // Narou and Kakuyomu EPUBs can contain sparse or irregular generated text
  // locations. Their CFI percentage may move backwards between page turns;
  // use the same displayed-spine mapping as the seek bar instead.
  if (window._preferSpineProgress) {
    var stablePosition = _spinePositionForLocation(start);
    if (stablePosition && stablePosition.count > 0) {
      if (location.atEnd) return 1;
      var stableDisplayed = start.displayed || {};
      var stablePage = Number(stableDisplayed.page);
      var stableTotal = Number(stableDisplayed.total);
      var stableWithin = stableTotal > 1 && Number.isFinite(stablePage)
        ? Math.max(0, Math.min(1, (stablePage - 1) / (stableTotal - 1)))
        : 0;
      return Math.max(0, Math.min(1,
        (stablePosition.index + stableWithin) / stablePosition.count));
    }
  }

  var textProgress = Number(start.percentage);
  if (book && book.locations && book.locations.total > 0 &&
      Number.isFinite(textProgress) && textProgress >= 0 && textProgress <= 1) {
    return textProgress;
  }

  var position = _spinePositionForLocation(start);
  if (!position || position.count === 0) return 0;
  if (location.atEnd) return 1;

  var displayed = start.displayed || {};
  var page = Number(displayed.page);
  var totalPages = Number(displayed.total);
  var withinItem = totalPages > 1 && Number.isFinite(page)
    ? Math.max(0, Math.min(1, (page - 1) / (totalPages - 1)))
    : 0;
  return Math.max(0, Math.min(1, (position.index + withinItem) / position.count));
}

function loadBook(cfi, direction, flow, snap, fontSize, foregroundColor, customCss, horizontalMargin, verticalMargin, forceHorizontalAxis, furiganaMode, verticalBlocks, allowEpubScripts, cachedLocations, twoPageSpread, preferSpineProgress) {
  _scrollCountedEnd = null;
  _pageCharsRequestId = 0;
  if (typeof furiganaMode === 'string') _furiganaMode = furiganaMode;
  _scrollView = (flow === 'scrolled');
  var uint8 = _epubBuf;
  _epubBuf = null;
  book.open(uint8);

  // When vertical text is disabled via CSS override, epub.js patches read
  // this flag and override the detected writing-mode to horizontal-tb,
  // ensuring correct horizontal pagination from the start.
  window._forceHorizontalAxis = !!forceHorizontalAxis;
  window._preferSpineProgress = !!preferSpineProgress;

  // Stacked block count for vertical text pagination (1 or 2).
  window._verticalBlockCount = (typeof verticalBlocks === 'number' && verticalBlocks >= 1)
    ? Math.floor(verticalBlocks) : 1;

  // Set initial margins from parameters
  if (typeof horizontalMargin === 'number') currentMargins.horizontal = horizontalMargin;
  if (typeof verticalMargin === 'number') currentMargins.vertical = verticalMargin;
  console.log('[EPUB_BRIDGE] initial margins h=' + currentMargins.horizontal + ' v=' + currentMargins.vertical);

  rendition = book.renderTo('viewer', {
    manager: 'default',
    flow: flow || 'paginated',
    spread: twoPageSpread === true ? 'auto' : 'none',
    minSpreadWidth: 760,
    width: '100vw',
    height: '100vh',
    snap: false,
    // EPUB files are untrusted input. Book scripts are opt-in in reader
    // settings, and remain disabled by default.
    allowScriptedContent: allowEpubScripts === true,
    defaultDirection: direction || 'ltr'
  });

  console.log('[EPUB_BRIDGE] rendition created with snap:false flow:' + (flow || 'paginated') + ' dir:' + (direction || 'ltr') + ' forceHorizontalAxis=' + window._forceHorizontalAxis + ' verticalBlocks=' + window._verticalBlockCount);
  console.log('[EPUB_BRIDGE] customCss: ' + JSON.stringify(customCss));

  // Apply initial theme
  updateTheme(foregroundColor, customCss);

  // Apply initial font size
  if (fontSize) {
    rendition.themes.fontSize(fontSize + 'px');
  }

  // Apply initial margins to .epub-container CSS before first display,
  // so Stage.size() reads the correct padding when calculating layout.
  applyMargins();

  // The epub.js patches (marked [MEKURU PATCH]) read window._forceHorizontalAxis
  // during the render chain and override the detected writing-mode to
  // horizontal-tb, so axis detection and CSS column layout are correct
  // from the start — no post-hoc re-layout needed.

  // Display at CFI or beginning.
  // epub.js silently hangs when a spine item has no manifest entry (no href),
  // because rendition.display() never resolves or rejects. To avoid an
  // infinite loading spinner, when displaying from the start (no CFI) we
  // wait for the book to be ready, then check whether the default first
  // section has a valid href and skip to the first one that does.
  if (cfi) {
    displayed = rendition.display(cfi);
  } else {
    displayed = book.ready.then(function () {
      var spine = book.spine;
      if (spine && spine.spineItems) {
        // Prefer the first *linear* item with an href. Non-linear sections
        // (e.g. InDesign covers with linear="no") have no next()/prev()
        // links in epub.js, so displaying one strands the reader — page
        // turning can never leave it. Fall back to the first item with an
        // href if nothing is linear.
        var fallback = -1;
        for (var i = 0; i < spine.spineItems.length; i++) {
          var spineItem = spine.spineItems[i];
          if (!spineItem.href) continue;
          if (spineItem.linear) {
            if (i > 0) {
              console.log('[EPUB_BRIDGE] skipping to first linear spine item at index ' + i);
            }
            return rendition.display(i);
          }
          if (fallback === -1) fallback = i;
        }
        if (fallback !== -1) {
          console.log('[EPUB_BRIDGE] no linear spine item found, displaying index ' + fallback);
          return rendition.display(fallback);
        }
      }
      return rendition.display();
    });
  }

  displayed.catch(function (err) {
    console.error('[EPUB_BRIDGE] display failed:', err);
  });

  // ── Events ────────────────────────────────────────────────────────

  rendition.on('displayed', function () {
    console.log('[EPUB_BRIDGE] displayed event fired');
    callDart('loaded');
  });

  rendition.on('resized', function () {
    // Recalculate the text grid after rotation, split-view, or a margin
    // change so the configured character and line counts follow the viewport.
    _renderedIframeDocs().forEach(applyPageFormatToDoc);
  });

  rendition.on('relocated', function (location) {
    if (!location || !location.start) return;
    _animateRelocatedPage(location);
    var percent = progressForLocation(location);
    // A single-page spread has no `end`; the page is then its own end.
    var endCfi = location.end ? location.end.cfi : location.start.cfi;
    // displayed.page (1-based) / total locates the page within the current
    // spine item; Readium locators want that as a 0-based fraction.
    var displayed = location.start.displayed;
    callDart('relocated', {
      startCfi: location.start.cfi,
      endCfi: endCfi,
      progress: percent,
      href: location.start.href || null,
      hrefProgression: (displayed && displayed.total > 0)
        ? ((displayed.page - 1) / displayed.total)
        : null,
      displayedPage: (displayed && Number(displayed.page) > 0 &&
        Number.isFinite(Number(displayed.page)))
        ? Number(displayed.page)
        : null,
      displayedTotal: (displayed && Number(displayed.total) > 0 &&
        Number.isFinite(Number(displayed.total)))
        ? Number(displayed.total)
        : null,
      displayedSpineIndex: (function () {
        var position = _spinePositionForLocation(location.start);
        return position ? position.index : null;
      })(),
      displayedSpineCount: (function () {
        var position = _spinePositionForLocation(location.start);
        return position ? position.count : null;
      })()
    });
    if (_scrollView) {
      reportNewScrollChars(location.start.cfi, endCfi);
    } else {
      reportPageChars(
        location.start.cfi,
        endCfi,
        location.start.cfi + '|' + endCfi,
        0
      );
    }
    updateImagePageOverlay(location.start.index);
  });

  rendition.on('displayError', function (err) {
    console.log('[EPUB_BRIDGE] displayError event:', err);
    callDart('displayError', String(err || 'display error'));
  });

  // ── TOC ───────────────────────────────────────────────────────────

  book.loaded.navigation.then(function (toc) {
    chapters = parseToc(toc);
    console.log('[EPUB_BRIDGE] TOC parsed, ' + chapters.length + ' top-level chapters');
    callDart('chapters', chapters);
  }).catch(function (err) {
    console.error('[EPUB_BRIDGE] TOC loading failed:', err);
    callDart('chapters', []);
  });

  // ── Locations (for progress) ──────────────────────────────────────

  // Generating them loads every section of the book, so Dart saves them per
  // book and passes them back as cachedLocations (null when there are none
  // yet). A change to how they are made (the 1600 below, or epub.js) must
  // bump EpubLocationsCache.version.
  book.ready.then(function () {
    if (cachedLocations) {
      book.locations.load(cachedLocations);
      console.log('[EPUB_BRIDGE] locations loaded from cache');
      callDart('locationsReady');
      return;
    }
    book.locations.generate(1600).then(function () {
      console.log('[EPUB_BRIDGE] locations generated');
      callDart('locationsReady', book.locations.save());
    }).catch(function (err) {
      console.warn('[EPUB_BRIDGE] locations generation failed (non-fatal):', err);
      callDart('locationsReady');
    });
  });

  // ── Selection ─────────────────────────────────────────────────────

  rendition.on('selected', function (cfiRange, contents) {
    // The finger that opened a highlight stays down into the native long
    // press, which selects a word under the highlight's sheet: drop it.
    if (Date.now() - _highlightPressTs < 2000) {
      var held = contents.window.getSelection();
      if (held) held.removeAllRanges();
      return;
    }
    hasSelection = true;
    try {
      var selectedText = '';
      var rect = null;
      var sel = contents.window.getSelection();
      if (sel && sel.rangeCount > 0) {
        var range = sel.getRangeAt(0);
        // Not sel.toString(): that includes the furigana of any ruby the
        // selection crosses, which would end up in the highlight's excerpt.
        selectedText = textWithoutRuby(range).replace(/\s+/g, ' ').trim();
        var clientRect = range.getBoundingClientRect();
        var iframe = contents.document.defaultView.frameElement;
        var iframeRect = iframe.getBoundingClientRect();
        var ww = window.innerWidth;
        var wh = window.innerHeight;
        rect = {
          left: (iframeRect.left + clientRect.left) / ww,
          top: (iframeRect.top + clientRect.top) / wh,
          width: clientRect.width / ww,
          height: clientRect.height / wh
        };
      }
      callDart('selection', {
        cfi: cfiRange.toString(),
        text: selectedText,
        rect: rect
      });
    } catch (e) {
      callDart('selection', {
        cfi: cfiRange.toString(),
        text: '',
        rect: null
      });
    }
  });

  // A section that unloads takes its selection with it and fires no
  // selectionchange (below); Dart would keep ignoring taps and page turns.
  rendition.on('relocated', function () {
    if (!hasSelection) return;
    var kept = rendition.getContents().some(function (c) {
      var sel = c.window.getSelection();
      return sel && sel.toString().length > 0;
    });
    if (!kept) {
      hasSelection = false;
      callDart('selectionCleared');
    }
  });

  // Monitor for selection clearing
  rendition.hooks.content.register(function (contents) {
    var doc = contents.window.document;
    _registerUserFont(contents.window, doc);

    doc.addEventListener('keydown', forwardPageTurnKey);

    // Furigana: inject visibility style and (lazily) generate ruby for kanji.
    applyFuriganaStyleToDoc(doc);
    processSectionForFurigana(doc);
    applyLineSpacingToDoc(doc);
    applyPageFormatToDoc(doc);
    applyImageAdjustmentsToDoc(doc);
    fitImagePage(contents);

    if (_scrollView) addScrollEndSpace(contents);

    doc.addEventListener('selectionchange', function () {
      var sel = contents.window.getSelection();
      var text = sel ? sel.toString() : '';

      if (!text && hasSelection) {
        hasSelection = false;
        callDart('selectionCleared');
      }
    });

    // ── Link click interception ───────────────────────────────────
    // When links are disabled, prevent <a> navigation so the
    // dictionary lookup (triggered by wordTapped) takes priority.
    doc.addEventListener('click', function (e) {
      if (!_disableLinks) return;
      var target = e.target;
      while (target && target.tagName !== 'A') {
        target = target.parentElement;
      }
      if (target && target.tagName === 'A') {
        e.preventDefault();
        e.stopPropagation();
        console.log('[EPUB_BRIDGE] link click prevented (disableLinks=true)');
      }
    }, true); // capture phase to intercept before epub.js

    // ── Input events (forward to Dart for tap-zone navigation) ────

    var lastTouchTs = 0;

    function forwardDown(clientX, clientY, source) {
      var coords = normalizedCoords({ clientX: clientX, clientY: clientY }, contents);
      if (!coords) return;
      console.log(
        '[EPUB_BRIDGE] touchDown(' + source + ') x=' +
          coords.x.toFixed(3) + ' y=' + coords.y.toFixed(3)
      );
      sendTouchDown(coords.x, coords.y);
    }

    function forwardUp(clientX, clientY, source) {
      // If text selection is active (native word or sentence),
      // don't trigger word lookup or page navigation.
      var sel = contents.window.getSelection();
      if (sel && sel.toString().length > 0) {
        console.log('[EPUB_BRIDGE] touchUp(' + source + ') skipped — selection active');
        return;
      }

      var coords = normalizedCoords({ clientX: clientX, clientY: clientY }, contents);
      if (!coords) return;

      // touchUp's fourth argument: this touch scrolled the strip (no lookup,
      // no tap-zone page turn).
      if (touchScrolledStrip()) {
        console.log('[EPUB_BRIDGE] touchUp(' + source + ') scrolled the strip');
        callDart('touchUp', coords.x, coords.y, false, true);
        return;
      }

      // Check if tap landed on a hyperlink
      var linkEl = getLinkAtPoint(clientX, clientY, doc);
      if (linkEl && !_disableLinks) {
        // Links are active — let epub.js handle navigation, skip dictionary
        console.log('[EPUB_BRIDGE] link tapped (active), skipping wordTapped: ' +
          (linkEl.getAttribute('href') || ''));
        return;
      }

      // Check if tap landed on text
      var textInfo = getTextAtPoint(clientX, clientY, doc);
      if (textInfo) {
        console.log(
          '[EPUB_BRIDGE] wordTapped(' + source + ') char="' +
            textInfo.tappedChar + '" offset=' + textInfo.charOffset +
            ' textLen=' + textInfo.surroundingText.length
        );
        callDart('wordTapped', {
          x: coords.x,
          y: coords.y,
          surroundingText: textInfo.surroundingText,
          charOffset: textInfo.charOffset,
          blockCharOffset: textInfo.blockCharOffset,
          tappedChar: textInfo.tappedChar
        });
      } else {
        // No text at tap point — send regular touchUp for page navigation,
        // naming the image under it: a double tap on one opens it.
        console.log(
          '[EPUB_BRIDGE] touchUp(' + source + ') x=' +
            coords.x.toFixed(3) + ' y=' + coords.y.toFixed(3)
        );
        callDart('touchUp', coords.x, coords.y, false, false,
          imageRef(contents, zoomableImageAt(doc, clientX, clientY)));
      }
    }

    doc.addEventListener('touchstart', function (e) {
      if (e.touches && e.touches.length > 0) {
        lastTouchTs = Date.now();
        var touch = e.touches[0];
        forwardDown(touch.clientX, touch.clientY, 'touch');
      }
    }, { passive: true });

    // ── Long press on an image or a highlight ───────────────────────
    // A finger held still on an image opens the zoom viewer; on one of the
    // reader's highlights, the highlight (a tap there still looks a word
    // up). The lift after it is no tap.
    var press = null;
    var pressOpened = false;
    var pinchActive = false;
    var pinchGesture = null;

    function cancelPress() {
      if (press) clearTimeout(press.timer);
      press = null;
    }

    doc.addEventListener('touchstart', function (e) {
      cancelPress();
      pressOpened = false;
      if (!e.touches || e.touches.length !== 1) return;
      var touch = e.touches[0];
      press = {
        x: touch.clientX,
        y: touch.clientY,
        timer: setTimeout(function () {
          var x = press.x;
          var y = press.y;
          press = null;
          var sel = contents.window.getSelection();
          if ((sel && sel.toString().length > 0) || touchScrolledStrip()) {
            return;
          }
          var image = zoomableImageAt(doc, x, y);
          if (image) {
            pressOpened = true;
            sendImageLongPress(contents, image);
            return;
          }
          var highlightCfi = highlightAtPoint(contents, x, y);
          var coords = normalizedCoords({ clientX: x, clientY: y }, contents);
          if (!highlightCfi || !coords) return;
          pressOpened = true;
          _highlightPressTs = Date.now();
          console.log('[EPUB_BRIDGE] highlight long-pressed');
          callDart('highlightPressed', highlightCfi, coords.x, coords.y);
        }, IMAGE_LONG_PRESS_MS)
      };
    }, { passive: true });

    doc.addEventListener('touchmove', function (e) {
      if (!press) return;
      var touch = e.touches && e.touches.length === 1 ? e.touches[0] : null;
      if (!touch || Math.abs(touch.clientX - press.x) > 10 ||
          Math.abs(touch.clientY - press.y) > 10) {
        cancelPress();
      }
    }, { passive: true });

    function touchDistance(a, b) {
      var dx = a.clientX - b.clientX;
      var dy = a.clientY - b.clientY;
      return Math.sqrt(dx * dx + dy * dy);
    }

    function imageForPinch(touches) {
      var first = touches[0];
      var second = touches[1];
      var centerX = (first.clientX + second.clientX) / 2;
      var centerY = (first.clientY + second.clientY) / 2;
      return zoomableImageAt(doc, centerX, centerY) ||
        zoomableImageAt(doc, first.clientX, first.clientY) ||
        zoomableImageAt(doc, second.clientX, second.clientY);
    }

    // Pinching an EPUB illustration opens the existing contain-fit zoom
    // viewer. It starts at the scale reached by the gesture, so the first
    // pinch zooms immediately without changing page layout or cropping the
    // image at its normal fitted size.
    doc.addEventListener('touchstart', function (e) {
      if (!e.touches || e.touches.length < 2 || pinchActive) return;
      cancelPress();
      pressOpened = false;
      pinchActive = true;
      callDart('touchCancelled');
      var first = e.touches[0];
      var second = e.touches[1];
      pinchGesture = {
        image: imageForPinch(e.touches),
        startDistance: Math.max(1, touchDistance(first, second)),
        scale: 1
      };
    }, { passive: true });

    doc.addEventListener('touchmove', function (e) {
      if (!pinchActive || !e.touches || e.touches.length < 2) return;
      if (pinchGesture) {
        var distance = touchDistance(e.touches[0], e.touches[1]);
        pinchGesture.scale = Math.max(
          0.5,
          Math.min(5, distance / pinchGesture.startDistance)
        );
      }
      if (e.cancelable) e.preventDefault();
    }, { passive: false });

    doc.addEventListener('touchcancel', function () {
      cancelPress();
      if (pinchActive) {
        pinchActive = false;
        pinchGesture = null;
        pressOpened = false;
      }
    }, { passive: true });

    // Android's own long-press menu (save image) would cover the viewer.
    doc.addEventListener('contextmenu', function (e) {
      if (e.target && e.target.closest && e.target.closest('img, svg')) {
        e.preventDefault();
      }
    });

    doc.addEventListener('touchend', function (e) {
      cancelPress();
      if (pinchActive) {
        if (e.touches && e.touches.length > 0) return;
        var finishedPinch = pinchGesture;
        pinchActive = false;
        pinchGesture = null;
        pressOpened = false;
        if (finishedPinch) {
          if (finishedPinch.image && finishedPinch.scale >= 1.12) {
            var imageRefForPinch = imageRef(contents, finishedPinch.image);
            if (imageRefForPinch) {
              imageRefForPinch.scale = finishedPinch.scale;
              callDart('imagePinched', imageRefForPinch);
            }
          } else if (!finishedPinch.image &&
              (finishedPinch.scale >= 1.12 || finishedPinch.scale <= 0.88)) {
            // Text pages have no zoomable image to open. Send the pinch ratio
            // to Flutter so it can update the EPUB font size and reflow pages.
            callDart('contentPinched', finishedPinch.scale);
          }
        }
        return;
      }
      if (pressOpened) {
        pressOpened = false;
        return;
      }
      if (e.changedTouches && e.changedTouches.length > 0) {
        lastTouchTs = Date.now();
        var touch = e.changedTouches[0];
        forwardUp(touch.clientX, touch.clientY, 'touch');
      }
    }, { passive: true });

    // iPad pointer/trackpad input can arrive as pointer events instead of
    // touch events. Forward those too, while skipping touch-pointer duplicates.
    doc.addEventListener('pointerdown', function (e) {
      if (e.pointerType === 'touch') return;
      forwardDown(e.clientX, e.clientY, 'pointer:' + e.pointerType);
    }, { passive: true });

    doc.addEventListener('pointerup', function (e) {
      if (e.pointerType === 'touch') return;
      forwardUp(e.clientX, e.clientY, 'pointer:' + e.pointerType);
    }, { passive: true });

    console.log('[EPUB_BRIDGE] content hook: input listeners attached');

    // Fallback for older engines without pointer events.
    if (!('PointerEvent' in contents.window)) {
      doc.addEventListener('mousedown', function (e) {
        if (Date.now() - lastTouchTs < 500) return;
        forwardDown(e.clientX, e.clientY, 'mouse');
      }, { passive: true });

      doc.addEventListener('mouseup', function (e) {
        if (Date.now() - lastTouchTs < 500) return;
        forwardUp(e.clientX, e.clientY, 'mouse');
      }, { passive: true });
    }
  });
}

// Scroll view: the strip's scroll position when the finger came down, so
// the lift can tell a drag (the strip moved) from a tap.
var _touchDownScroll = null;

// x and y are fractions of the viewport. In scroll view, also say where the
// strip stood when the finger came down: a drag only changes chapter when it
// started at an edge.
function sendTouchDown(x, y) {
  unpinScroll();
  _touchDownScroll = stripScroll();
  callDart('touchDown', x, y, _scrollView ? scrollEdges() : null);
}

function stripScroll() {
  return rendition && rendition.manager ? rendition.manager.scrollPosition() : null;
}

// True when the touch now lifting scrolled the scroll-view strip. Such a
// drag is never a tap, however short: native scrolling starts after a few
// pixels, well below Dart's swipe threshold.
function touchScrolledStrip() {
  var now = stripScroll();
  return _scrollView && !!_touchDownScroll && !!now &&
    (Math.abs(now[0] - _touchDownScroll[0]) > 1 || Math.abs(now[1] - _touchDownScroll[1]) > 1);
}

// ── Page margins ──────────────────────────────────────────────────────
// Touches on the margins around the epub.js container land on this page,
// never in the book's iframe, so the content hook above misses them.
// touchUp's third argument says the finger lifted above or below the text:
// Dart shows the controls for a tap there, like a tap in the center.

function forwardMarginDown(clientX, clientY) {
  sendTouchDown(clientX / window.innerWidth, clientY / window.innerHeight);
}

function forwardMarginUp(clientX, clientY) {
  var box = rendition && rendition.manager &&
    rendition.manager.container.getBoundingClientRect();
  var topOrBottom = !!box && (clientY < box.top || clientY > box.bottom);
  callDart('touchUp', clientX / window.innerWidth, clientY / window.innerHeight, topOrBottom);
}

document.addEventListener('touchstart', function (e) {
  forwardMarginDown(e.touches[0].clientX, e.touches[0].clientY);
}, { passive: true });

document.addEventListener('touchend', function (e) {
  forwardMarginUp(e.changedTouches[0].clientX, e.changedTouches[0].clientY);
}, { passive: true });

document.addEventListener('pointerdown', function (e) {
  if (e.pointerType !== 'touch') forwardMarginDown(e.clientX, e.clientY);
}, { passive: true });

document.addEventListener('pointerup', function (e) {
  if (e.pointerType !== 'touch') forwardMarginUp(e.clientX, e.clientY);
}, { passive: true });

// ── Navigation (section-aware — bypasses epub.js broken scroll-delta logic) ──

// Where the reader is. epub.js reports no location for an empty section,
// which in scroll view is a strip with nothing to scroll, so fall back to
// the section on screen: next() and previous() can still leave it.
function currentStart() {
  if (!rendition) return null;
  // `rendition.location` is event-driven and can lag one page behind when a
  // touch turn lands at the end of a section. Ask the manager for the live
  // visible range before deciding whether this turn can advance.
  try {
    var liveLocation = rendition.currentLocation();
    if (liveLocation && liveLocation.start) {
      rendition.location = liveLocation;
      return liveLocation.start;
    }
  } catch (e) {
    console.warn('[EPUB_BRIDGE] current location refresh failed:', e);
  }
  if (rendition.location && rendition.location.start) return rendition.location.start;
  var view = rendition.manager && rendition.manager.views.last();
  return view ? { index: view.section.index, cfi: '', displayed: null } : null;
}

function next() {
  unpinScroll();
  var start = currentStart();
  if (!start) {
    console.log('[EPUB_BRIDGE] next() called but nothing is displayed yet');
    return false;
  }
  var currentPage = start.displayed ? start.displayed.page : 1;
  var totalPages = start.displayed ? start.displayed.total : 1;
  var mgrAxis = rendition.manager ? rendition.manager.settings.axis : '?';
  var mgrDir = rendition.manager ? rendition.manager.settings.direction : '?';
  console.log('[EPUB_BRIDGE] next() page=' + currentPage + '/' + totalPages +
    ' sectionIndex=' + start.index + ' cfi=' + start.cfi +
    ' axis=' + mgrAxis + ' dir=' + mgrDir);

  var edges = _scrollView ? scrollEdges() : null;
  // In a two-page spread, the visible range can start on the penultimate
  // page while its end is already the final page. Testing only
  // start.displayed.page below then calls rendition.next(), which has no
  // next section to show and silently does nothing. epub.js computes atEnd
  // from the end of the visible range, so use that authoritative boundary.
  // In scroll mode, still let the current strip reach its physical edge
  // before advancing the surrounding novel to its next episode.
  if (rendition.location && rendition.location.atEnd &&
      (!edges || edges.atEnd)) {
    console.log('[EPUB_BRIDGE] next() reached end of book');
    callDart('reachedEnd');
    return true;
  } else if (edges && !edges.atEnd) {
    console.log('[EPUB_BRIDGE] next() scroll view: one screen forward');
    scrollStrip(screenLength());
    return false;
  } else if (!edges && currentPage < totalPages) {
    // More pages within this section — epub.js scroll-within-section works fine
    console.log('[EPUB_BRIDGE] next() scrolling within section');
    if (!_scrollView) {
      _pageTurnAnimationSign = 1;
      _pageTurnAnimationPending = true;
    }
    rendition.next();
    return false;
  } else {
    // At last page of section — directly navigate to next spine item
    // This bypasses the broken DefaultViewManager.next() delta comparison
    var spineItem = book.spine.get(start.index);
    if (spineItem) {
      var nextItem = spineItem.next();
      if (nextItem) {
        console.log('[EPUB_BRIDGE] next() jumping to section index=' +
          nextItem.index + ' href=' + nextItem.href);
        if (!_scrollView) {
          _pageTurnAnimationSign = 1;
          _pageTurnAnimationPending = true;
        }
        rendition.display(nextItem.href);
      } else {
        console.log('[EPUB_BRIDGE] next() already at last section');
        // Generated web-novel EPUBs contain one episode, so their final
        // spine section is the episode boundary. Let Dart advance the
        // surrounding novel reader; ordinary EPUBs simply ignore this event.
        callDart('reachedEnd');
        return true;
      }
    } else {
      console.log('[EPUB_BRIDGE] next() could not get spine item at index=' + start.index);
    }
  }
  return false;
}

function previous() {
  unpinScroll();
  var start = currentStart();
  if (!start) {
    console.log('[EPUB_BRIDGE] previous() called but nothing is displayed yet');
    return;
  }
  var currentPage = start.displayed ? start.displayed.page : 1;
  var totalPages = start.displayed ? start.displayed.total : 1;
  var mgrAxis = rendition.manager ? rendition.manager.settings.axis : '?';
  var mgrDir = rendition.manager ? rendition.manager.settings.direction : '?';
  console.log('[EPUB_BRIDGE] previous() page=' + currentPage + '/' + totalPages +
    ' sectionIndex=' + start.index + ' cfi=' + start.cfi +
    ' axis=' + mgrAxis + ' dir=' + mgrDir);

  var edges = _scrollView ? scrollEdges() : null;
  if (edges && !edges.atStart) {
    console.log('[EPUB_BRIDGE] previous() scroll view: one screen back');
    scrollStrip(-screenLength());
  } else if (!edges && currentPage > 1) {
    // More pages before this one in the section — scroll backwards within section
    console.log('[EPUB_BRIDGE] previous() scrolling within section');
    if (!_scrollView) {
      _pageTurnAnimationSign = -1;
      _pageTurnAnimationPending = true;
    }
    rendition.prev();
  } else {
    // At first page of section — navigate to LAST page of previous spine item
    var spineItem = book.spine.get(start.index);
    if (spineItem) {
      var prevItem = spineItem.prev();
      if (prevItem) {
        console.log('[EPUB_BRIDGE] previous() jumping to end of section index=' +
          prevItem.index + ' href=' + prevItem.href);
        if (!_scrollView) {
          _pageTurnAnimationSign = -1;
        }
        // Display the previous section, then scroll the manager's container
        // to the last page. epub.js paginates using CSS columns; the axis
        // determines whether pagination is horizontal or vertical.
        // For vertical Japanese text (writing-mode: vertical-rl), the axis
        // is "vertical" and pages scroll top-to-bottom.
        rendition.display(prevItem.href).then(function () {
          // Scroll view: display() shows the new view in the same promise
          // chain, so it is moved to its end before anything is painted.
          if (_scrollView) {
            pinScrollEnd();
            return;
          }
          // Wait for a rAF + microtask so the browser has a chance to
          // finish layout (especially for sections containing images
          // whose height isn't known until the image loads).
          requestAnimationFrame(function () {
            setTimeout(function () {
              snapToLastPage('previous');
            }, 0);
          });
        });
      } else {
        console.log('[EPUB_BRIDGE] previous() already at first section');
      }
    } else {
      console.log('[EPUB_BRIDGE] previous() could not get spine item at index=' + start.index);
    }
  }
}

function toCfi(cfi) {
  _displayCfi(cfi);
}

// toCfi, as a promise for the page being on screen.
function _displayCfi(cfi) {
  unpinScroll();
  if (!rendition) return Promise.resolve();
  return rendition.display(cfi).then(function () {
    requestAnimationFrame(function () {
      setTimeout(function () {
        snapToNearestPage();
      }, 0);
    });
  }).catch(function (err) {
    console.error('[EPUB_BRIDGE] toCfi display failed: ' + err);
  });
}

function _seekSpineProgress(progress) {
  // Used for image-only EPUBs, incomplete location maps, or a CFI that epub.js
  // cannot display. Keep the same linear spine order as progressForLocation().
  var spineItems = book.spine && book.spine.spineItems || [];
  var items = spineItems.filter(function (item) {
    return item.href && item.linear;
  });
  if (!items.length) {
    items = spineItems.filter(function (item) { return !!item.href; });
  }
  if (!items.length) return;

  var scaled = progress * items.length;
  var index = Math.min(items.length - 1, Math.floor(scaled));
  var withinItem = progress >= 1 ? 1 : scaled - index;
  var targetHref = items[index].href;
  unpinScroll();
  rendition.display(targetHref).then(function () {
    if (withinItem <= 0 || !rendition.location || !rendition.location.start) {
      return;
    }
    var displayed = rendition.location.start.displayed || {};
    var total = Number(displayed.total);
    if (!(total > 1) || !Number.isFinite(Number(displayed.page))) return;
    var targetPage = Math.round(withinItem * (total - 1)) + 1;
    _advanceDisplayedPageTo(targetPage);
  }).catch(function (err) {
    console.error('[EPUB_BRIDGE] spine seek failed:', err);
  });
}

// A rendition turn can move one or two displayed pages, depending on the
// current spread. Stop when the target is reached or crossed instead of
// assuming every `next()` changes the page number by exactly one.
function _advanceDisplayedPageTo(targetPage, seekToken) {
  return new Promise(function (resolve) {
    var first = rendition.location && rendition.location.start &&
      rendition.location.start.displayed || {};
    var firstPage = Number(first.page);
    if (!Number.isFinite(firstPage)) {
      resolve(false);
      return;
    }
    var direction = targetPage === firstPage ? 0 : (targetPage > firstPage ? 1 : -1);
    var turns = 0;
    function advance() {
      if (seekToken != null && seekToken !== _displayedProgressSeekToken) {
        resolve(false);
        return;
      }
      var displayed = rendition.location && rendition.location.start &&
        rendition.location.start.displayed || {};
      var page = Number(displayed.page);
      var reached = Number.isFinite(page) && (direction === 0 ||
        (direction > 0 ? page >= targetPage : page <= targetPage));
      if (reached || turns >= 5000) {
        resolve(true);
        return;
      }
      turns++;
      Promise.resolve(direction > 0 ? rendition.next() : rendition.prev())
        .then(advance)
        .catch(function (err) {
          console.warn('[EPUB_BRIDGE] displayed-page seek failed:', err);
          resolve(false);
        });
    }
    advance();
  });
}

function _runDisplayedProgressSeekQueue() {
  if (_displayedProgressSeekWorkerRunning) return;
  _displayedProgressSeekWorkerRunning = true;

  (async function () {
    try {
      while (_displayedProgressSeekRequest) {
        var request = _displayedProgressSeekRequest;
        _displayedProgressSeekRequest = null;
        var items = _linearSpineItems();
        if (!items.length) {
          toProgress(request.progress);
          continue;
        }

        var scaled = request.progress * items.length;
        var index = Math.min(items.length - 1, Math.floor(scaled));
        var withinItem = request.progress >= 1 ? 1 : scaled - index;
        unpinScroll();
        await rendition.display(items[index].href);
        if (request.token !== _displayedProgressSeekToken) continue;

        var displayed = rendition.location && rendition.location.start &&
          rendition.location.start.displayed || {};
        var total = Number(displayed.total);
        var page = Number(displayed.page);
        if (!(total > 0) || !Number.isFinite(page)) continue;
        var targetPage = total <= 1
          ? 1
          : Math.round(withinItem * (total - 1)) + 1;
        await _advanceDisplayedPageTo(targetPage, request.token);
      }
    } catch (err) {
      console.warn('[EPUB_BRIDGE] displayed-spine seek failed:', err);
    } finally {
      _displayedProgressSeekWorkerRunning = false;
      // A newer slider value can arrive as the last awaited navigation
      // settles. Recheck after releasing the worker before reporting done.
      if (_displayedProgressSeekRequest) {
        _runDisplayedProgressSeekQueue();
        return;
      }
      var currentLocation = rendition && rendition.location;
      var actualProgress = currentLocation
        ? progressForLocation(currentLocation)
        : null;
      callDart('displayedProgressSeekSettled', actualProgress);
    }
  })();
}

function toDisplayedProgress(progress) {
  progress = Number(progress);
  if (!Number.isFinite(progress) || !rendition || !book) return;
  progress = Math.max(0, Math.min(1, progress));
  var token = ++_displayedProgressSeekToken;
  _displayedProgressSeekRequest = { progress: progress, token: token };
  _runDisplayedProgressSeekQueue();
}

function toProgress(progress) {
  progress = Number(progress);
  if (!Number.isFinite(progress) || !rendition || !book) return;
  progress = Math.max(0, Math.min(1, progress));

  // A valid location table gives accurate, within-chapter navigation. It may
  // exist before generation finishes, though, and image-only books have no
  // text locations at all. cfiFromPercentage() returns -1 in both cases;
  // passing that to rendition.display() leaves the seek bar looking alive
  // while the page never moves.
  if (book.locations && book.locations.total > 0) {
    var cfi = null;
    try {
      cfi = book.locations.cfiFromPercentage(progress);
    } catch (err) {
      console.warn('[EPUB_BRIDGE] CFI seek target unavailable:', err);
    }
    if (typeof cfi === 'string' && cfi.indexOf('epubcfi(') === 0) {
      unpinScroll();
      rendition.display(cfi).then(function () {
        requestAnimationFrame(function () {
          setTimeout(snapToNearestPage, 0);
        });
      }).catch(function (err) {
        console.warn('[EPUB_BRIDGE] CFI seek failed; using spine:', err);
        _seekSpineProgress(progress);
      });
      return;
    }
  }

  _seekSpineProgress(progress);
}

function getCurrentLocation() {
  if (!rendition || !rendition.location || !rendition.location.start) return;
  var loc = rendition.location;
  callDart('currentLocation', {
    startCfi: loc.start.cfi,
    endCfi: loc.end ? loc.end.cfi : loc.start.cfi,
    progress: loc.start.percentage
  });
}

// ── TOC parsing ───────────────────────────────────────────────────────

function parseToc(toc) {
  // epub.js may pass a Navigation object with .toc property, or a plain array
  console.log('[EPUB_BRIDGE] parseToc raw type=' + typeof toc +
    ' isArray=' + Array.isArray(toc) +
    ' has .toc=' + !!(toc && toc.toc) +
    ' length=' + (toc ? (toc.length || (toc.toc && toc.toc.length) || 0) : 0));
  var items = Array.isArray(toc) ? toc : (toc && toc.toc ? toc.toc : []);
  function walk(list) {
    var result = [];
    for (var i = 0; i < list.length; i++) {
      var item = list[i];
      if (!item) continue;
      result.push({
        title: (item.label || item.title || '').trim(),
        href: item.href || '',
        id: item.id || '',
        subitems: item.subitems ? walk(item.subitems) : []
      });
    }
    return result;
  }
  return walk(items);
}

function getChapters() {
  return chapters;
}

// The table of contents placed against the position `cfi`, for Dart's
// pickChapterTitle(): { spine: the position's spine index, toc: one
// [title, spine index (-1: none), anchorAfter] per entry, depth first }.
// Hrefs resolve as the chapter list's navigation does (spine.get()).
// anchorAfter is only checked in the position's own spine item, which is
// on screen: whether the entry's #anchor starts after the position, null
// when that cannot be told.
function tocPlacement(cfi) {
  var target = new ePub.CFI(cfi);
  var doc = null;
  var at = null;
  rendition.getContents().forEach(function (contents) {
    if (contents.sectionIndex !== target.spinePos) return;
    doc = contents.document;
    try {
      at = target.toRange(doc);
    } catch (e) {
      console.log('[EPUB_BRIDGE] tocPlacement: CFI not found:', e);
    }
  });
  var toc = [];
  (function walk(items) {
    items.forEach(function (item) {
      var section = book.spine.get(item.href);
      var index = section ? section.index : -1;
      var after = index === target.spinePos
        ? anchorIsAfter(item.href, doc, at)
        : false;
      toc.push([item.title, index, after]);
      walk(item.subitems);
    });
  })(chapters);
  return JSON.stringify({ spine: target.spinePos, toc: toc });
}

function anchorIsAfter(href, doc, at) {
  var hash = href.indexOf('#');
  if (hash === -1) return false; // the file's own start
  try {
    var el = doc.getElementById(decodeURIComponent(href.slice(hash + 1)));
    if (!el) return null;
    var anchor = doc.createRange();
    anchor.setStartBefore(el);
    return anchor.compareBoundaryPoints(Range.START_TO_START, at) > 0;
  } catch (e) {
    return null; // section not on screen, CFI not found, bad fragment
  }
}

// ── Display settings ──────────────────────────────────────────────────

function setFontSize(size) {
  if (!rendition) return;
  rendition.themes.fontSize(size + 'px');

  // Force epub.js to re-layout so annotation highlights (word highlight,
  // persistent highlights) update their visual position after the text
  // reflows. Same pattern as setMargins() — without this, SVG overlays stay
  // at stale coordinates. resize() re-displays the current location itself
  // (Rendition.onResized).
  if (rendition.manager) {
    rendition.manager._stageSize = undefined;
    rendition.resize();
  }
}

function updateTheme(foregroundColor, customCss) {
  if (!rendition) return;
  var rules = {};
  if (customCss) {
    try {
      var parsed = typeof customCss === 'string' ? JSON.parse(customCss) : customCss;
      for (var selector in parsed) {
        if (parsed.hasOwnProperty(selector)) {
          rules[selector] = parsed[selector];
        }
      }
    } catch (e) {
      console.error('updateTheme parse error:', e);
    }
  }
  if (foregroundColor) {
    if (!rules['body']) rules['body'] = {};
    rules['body']['color'] = foregroundColor + ' !important';
  }
  console.log('[EPUB_BRIDGE] updateTheme rules: ' + JSON.stringify(rules));
  // epub.js appends theme rules to the chapter's existing theme stylesheet,
  // so a rule the new theme drops (the font override, when going back to the
  // book's own font) would stay in force. Start loaded chapters from an empty
  // one; register() then injects the full new theme into a fresh sheet.
  rendition.getContents().forEach(function (contents) {
    var sheet = contents.document &&
        contents.document.getElementById('epubjs-inserted-css-default');
    if (sheet) sheet.remove();
  });
  rendition.themes.register('default', rules);
  rendition.themes.select('default');
}

// ── Background color ─────────────────────────────────────────────────

function setBodyBackground(color) {
  if (document.documentElement) document.documentElement.style.background = color;
  document.body.style.background = color;
  var viewer = document.getElementById('viewer');
  if (viewer) viewer.style.background = color;
  console.log('[EPUB_BRIDGE] setBodyBackground: ' + color);
}

// ── Disable links ────────────────────────────────────────────────────

function setDisableLinks(val) {
  _disableLinks = !!val;
  console.log('[EPUB_BRIDGE] setDisableLinks: ' + _disableLinks);
}

// ── Furigana ─────────────────────────────────────────────────────────

var _kanjiRegex = /[一-鿿㐀-䶿々〆ヵヶ]/;
// Module-level cache of generated annotations by text content. MeCab is
// deterministic, so re-rendered sections (resize, font change) reuse results.
var _furiganaCache = new Map();
var FURI_CACHE_MAX = 4000;

function _renderedIframeDocs() {
  var docs = [];
  if (!rendition || !rendition.manager || !rendition.manager.views) return docs;
  var views = rendition.manager.views._views || [];
  for (var i = 0; i < views.length; i++) {
    var v = views[i];
    var doc = (v && v.document) ||
      (v && v.iframe && v.iframe.contentDocument) ||
      null;
    if (doc) docs.push(doc);
  }
  return docs;
}

// What each furigana mode does. 'hide' and 'book' never generate; they only
// differ in which ruby the injected CSS hides. In 'book' the class selector
// matters after an all -> book switch mid-session: generated ruby already
// sits in the DOM and is never torn down, so CSS is what separates it from
// the publisher's own ruby. In the filtered modes ('aboveLevel' by JLPT
// level, 'wanikani' by the reader's known kanji) the Dart-side filter also
// wins over the publisher: _classifyAuthoredRuby tags authored ruby whose
// base is entirely below the threshold, and the mode's CSS hides only those
// tags — so switching back to 'book' restores the authored ruby untouched.
// Unknown mode strings fall back to 'book', matching furiganaModeFromString
// on the Dart side.
// Filtered modes hide the authored ruby _classifyAuthoredRuby tagged.
var FILTERED_RUBY_CSS =
  'ruby.mekuru-below-level > rt, ruby.mekuru-below-level > rp ' +
  '{ display: none !important; }';
var FURIGANA_MODES = {
  hide: {
    generate: false,
    css: 'ruby > rt, ruby > rp { display: none !important; }'
  },
  book: {
    generate: false,
    css: 'ruby.mekuru-furigana > rt, ruby.mekuru-furigana > rp ' +
         '{ display: none !important; }'
  },
  all: { generate: true, css: '' },
  // The two filtered modes share mechanics; only the Dart predicate differs.
  aboveLevel: { generate: true, filtered: true, css: FILTERED_RUBY_CSS },
  wanikani: { generate: true, filtered: true, css: FILTERED_RUBY_CSS }
};

function _furiganaBehavior() {
  return FURIGANA_MODES[_furiganaMode] || FURIGANA_MODES.book;
}

function _isFilteredMode(mode) {
  return !!(FURIGANA_MODES[mode] && FURIGANA_MODES[mode].filtered);
}

function applyFuriganaStyleToDoc(doc) {
  if (!doc || !doc.head) return;
  var styleEl = doc.getElementById('__mekuruFuriganaStyle');
  if (!styleEl) {
    styleEl = doc.createElement('style');
    styleEl.id = '__mekuruFuriganaStyle';
    doc.head.appendChild(styleEl);
  }
  styleEl.textContent = _furiganaBehavior().css;
}

// Unwraps every generated <ruby class="mekuru-furigana"> back to its base
// text node (generated ruby is always [text, <rt>], built in
// _applyFuriganaAnnotation). normalize() merges the fragments back into
// whole text nodes so a re-walk sees the original run and cache keys line
// up again.
function _removeGeneratedFurigana(doc) {
  if (!doc || !doc.body) return;
  var rubies = doc.body.querySelectorAll('ruby.mekuru-furigana');
  if (!rubies.length) return;
  for (var i = 0; i < rubies.length; i++) {
    var ruby = rubies[i];
    ruby.parentNode.replaceChild(ruby.firstChild, ruby);
  }
  doc.body.normalize();
}

function setFuriganaMode(mode) {
  var next = (typeof mode === 'string') ? mode : 'book';
  var prev = _furiganaMode;
  _furiganaMode = next;
  console.log('[EPUB_BRIDGE] setFuriganaMode: ' + _furiganaMode);
  // Filtered-mode annotations are decided per-word on the Dart side, so
  // entering, leaving, or re-selecting one (a threshold or known-kanji
  // change re-pushes the same mode) invalidates both the cache and
  // already-injected ruby. The re-walk also re-runs _classifyAuthoredRuby
  // against the new threshold.
  var rebuild = _isFilteredMode(next) || _isFilteredMode(prev);
  if (rebuild) _furiganaCache.clear();
  // A mode that generates nothing must leave nothing generated behind.
  // Generated <ruby> wrappers shift the child indices a CFI is built from,
  // and a section reloaded in such a mode (any re-layout reloads it) comes
  // back without them: a location CFI taken while they were still in the
  // DOM then resolves nowhere ("No startContainer found") and the reader
  // falls back to the start of the section.
  var strip = rebuild || !_furiganaBehavior().generate;
  var stripped = false;
  var docs = _renderedIframeDocs();
  for (var i = 0; i < docs.length; i++) {
    if (strip) {
      if (docs[i].body &&
          docs[i].body.querySelector('ruby.mekuru-furigana')) {
        stripped = true;
        _removeGeneratedFurigana(docs[i]);
        _refreshAnnotations(docs[i]);
      }
      _furiganaProcessedDocs.delete(docs[i]);
    }
    applyFuriganaStyleToDoc(docs[i]);
    processSectionForFurigana(docs[i]);
  }
  // The stored location was computed against the wrappers just removed;
  // recompute it (and let Dart re-save progress) against the clean DOM.
  if (stripped && !_furiganaBehavior().generate && rendition) {
    rendition.reportLocation();
  }
}

// Tags publisher-authored ruby whose base text is entirely below the
// current filtered mode's threshold (JLPT level or known kanji) so the
// mode's CSS hides its rt. Tag-only — the ruby is never unwrapped, so
// leaving the mode restores it via the CSS swap. The verdict comes from
// Dart's authoredRubyStripFor (a pure character check, so no MeCab
// dependency) in one batched round-trip per section; if the call fails
// nothing is tagged and the authored ruby stays visible — the safe default.
function _classifyAuthoredRuby(doc) {
  var rubies = doc.body.querySelectorAll('ruby:not(.mekuru-furigana)');
  if (!rubies.length) return;
  var bases = [];
  for (var i = 0; i < rubies.length; i++) {
    // Base text = everything but rt/rp.
    var clone = rubies[i].cloneNode(true);
    var drops = clone.querySelectorAll('rt, rp');
    for (var j = 0; j < drops.length; j++) drops[j].remove();
    bases.push(clone.textContent);
  }
  callDartAsync('needsFurigana', bases).then(function (flags) {
    if (!Array.isArray(flags)) return;
    var below = 0;
    for (var i = 0; i < rubies.length && i < flags.length; i++) {
      var belowLevel = flags[i] === false;
      if (belowLevel) below++;
      rubies[i].classList.toggle('mekuru-below-level', belowLevel);
    }
    // Contract with integration_test/shared/word_tap_scenario.dart, which
    // asserts this exact phrasing (with the mode name in front).
    console.log('[EPUB_BRIDGE] ' + _furiganaMode + ' authored ruby: ' +
                below + ' of ' + rubies.length + ' below level');
  }, function (e) {
    console.error('[EPUB_BRIDGE] needsFurigana failed:', e);
  });
}

function processSectionForFurigana(doc) {
  if (!doc || !doc.body) return;
  if (!_furiganaBehavior().generate) return;
  if (_furiganaProcessedDocs.has(doc)) return;
  _furiganaProcessedDocs.add(doc);

  if (_isFilteredMode(_furiganaMode)) _classifyAuthoredRuby(doc);

  // SHOW_ELEMENT lets us FILTER_REJECT entire ruby/script/style subtrees
  // up-front; without it the walker would visit each text node and we'd
  // have to walk its ancestor chain.
  var walker = doc.createTreeWalker(
    doc.body,
    NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT,
    {
      acceptNode: function (node) {
        if (node.nodeType === 1) {
          var tag = node.nodeName && node.nodeName.toLowerCase();
          if (tag === 'ruby' || tag === 'rt' || tag === 'rp' ||
              tag === 'script' || tag === 'style') {
            return NodeFilter.FILTER_REJECT;
          }
          return NodeFilter.FILTER_SKIP;
        }
        if (!node.nodeValue || !_kanjiRegex.test(node.nodeValue)) {
          return NodeFilter.FILTER_REJECT;
        }
        return NodeFilter.FILTER_ACCEPT;
      }
    }
  );

  var cachedHits = []; // [node, annotation]
  var uncachedNodes = [];
  var uncachedInputs = [];
  var n;
  while ((n = walker.nextNode())) {
    var val = n.nodeValue;
    var cached = _furiganaCache.get(val);
    if (cached !== undefined) {
      // Failed lookups are cached too; skip them instead of re-requesting
      // the same un-annotatable text over the bridge on every re-render.
      if (!cached.failed) {
        cachedHits.push([n, cached]);
      }
    } else {
      uncachedNodes.push(n);
      uncachedInputs.push(val);
    }
  }

  for (var i = 0; i < cachedHits.length; i++) {
    _applyFuriganaAnnotation(doc, cachedHits[i][0], cachedHits[i][1]);
  }

  if (uncachedNodes.length === 0) {
    if (cachedHits.length > 0) _furiganaApplied(doc);
    return;
  }

  var BATCH = 50;
  var batchPromises = [];
  var tokenizerUnavailable = false;
  for (var start = 0; start < uncachedNodes.length; start += BATCH) {
    var sliceNodes = uncachedNodes.slice(start, start + BATCH);
    var sliceInputs = uncachedInputs.slice(start, start + BATCH);
    batchPromises.push(
      callDartAsync('generateFurigana', sliceInputs)
        .then((function (nodesRef, inputsRef) {
          return function (annotations) {
            if (!Array.isArray(annotations)) {
              // null = tokenizer unavailable (MeCab could not come up).
              // Cache nothing so these texts are re-requested later.
              tokenizerUnavailable = true;
              return;
            }
            for (var j = 0; j < nodesRef.length && j < annotations.length; j++) {
              var ann = annotations[j];
              _cacheFurigana(inputsRef[j], ann);
              _applyFuriganaAnnotation(doc, nodesRef[j], ann);
            }
          };
        })(sliceNodes, sliceInputs), function (e) {
          // Rejection of the bridge call itself; the batch produced nothing,
          // so treat it like an unavailable tokenizer and retry later.
          tokenizerUnavailable = true;
          console.error('[EPUB_BRIDGE] generateFurigana failed:', e);
        })
        .catch(function (e) {
          // Error while applying delivered annotations; they are cached, so
          // there is nothing to retry — log only.
          console.error('[EPUB_BRIDGE] furigana apply failed:', e);
        })
    );
  }
  // Ruby fills in progressively as batches resolve. When any batch came back
  // without a tokenizer, un-mark the doc once after all batches settle — not
  // per batch, which would let a concurrent trigger (mode toggle, re-render)
  // re-walk the section mid-flight — so a later pass retries instead of the
  // section staying furigana-less for the whole webview session.
  Promise.all(batchPromises).then(function () {
    _furiganaApplied(doc);
    if (tokenizerUnavailable) {
      _furiganaProcessedDocs.delete(doc);
      console.warn('[EPUB_BRIDGE] furigana tokenizer unavailable; section left for retry');
    }
  });
}

// A section's generated furigana is in: redraw its annotations, and let
// Dart check the bookmark icon again (see normalizeCfis()).
function _furiganaApplied(doc) {
  _refreshAnnotations(doc);
  callDart('furiganaApplied');
}

// Generated furigana replaces the text nodes an annotation was drawn on,
// which empties its range: draw the section's annotations (highlights and
// underlines) again once the ruby has gone in or out.
function _refreshAnnotations(doc) {
  if (!rendition) return;
  rendition.views().forEach(function (view) {
    if (!view.contents || view.contents.document !== doc) return;
    rendition.annotations.clear(view);
    rendition.annotations.inject(view);
  });
}

function _cacheFurigana(text, ann) {
  // Cache failures as a sentinel so the text isn't re-requested forever.
  if (!ann) ann = { failed: true };
  if (_furiganaCache.size >= FURI_CACHE_MAX) {
    // Simple FIFO eviction: drop the oldest entry. Map preserves insertion
    // order, so .keys().next() gives the oldest key.
    var oldest = _furiganaCache.keys().next().value;
    _furiganaCache.delete(oldest);
  }
  _furiganaCache.set(text, ann);
}

function _applyFuriganaAnnotation(doc, node, ann) {
  if (!node.parentNode || !ann || ann.failed || !Array.isArray(ann.segments)) {
    return;
  }
  var hasRuby = false;
  for (var i = 0; i < ann.segments.length; i++) {
    if (ann.segments[i] && ann.segments[i].f) { hasRuby = true; break; }
  }
  if (!hasRuby) return;

  var fragment = doc.createDocumentFragment();
  for (var k = 0; k < ann.segments.length; k++) {
    var seg = ann.segments[k];
    if (!seg || typeof seg.t !== 'string') continue;
    if (seg.f) {
      // Put the base text directly inside <ruby>; the existing tap-redirect
      // code (getTextAtPoint) expects a text-node child, not <rb>.
      var ruby = doc.createElement('ruby');
      // Tag generated ruby so 'book' mode CSS can hide it without touching
      // the publisher's own ruby.
      ruby.setAttribute('class', 'mekuru-furigana');
      ruby.appendChild(doc.createTextNode(seg.t));
      var rt = doc.createElement('rt');
      rt.textContent = seg.f;
      ruby.appendChild(rt);
      fragment.appendChild(ruby);
    } else {
      fragment.appendChild(doc.createTextNode(seg.t));
    }
  }
  node.parentNode.replaceChild(fragment, node);
}

// ── Image pages ──────────────────────────────────────────────────────

// A section holding nothing but one image is fitted to the EPUB page without
// cropping. An optional top-level overlay can enlarge it to screen width
// without changing epub.js layout or page navigation.
function fitImagePage(contents) {
  if (rendition._layout.name === 'pre-paginated') return;
  var doc = contents.document;
  var body = doc.body;
  if (!body) return;
  // Images first: a text chapter rarely has exactly one, so its text is
  // never copied out.
  var images = body.querySelectorAll('img, svg image');
  if (images.length !== 1 || /\S/.test(body.textContent)) return;
  var image = images[0];
  var target = image.localName === 'img' ? image : image.closest('svg');
  // Hide the in-frame copy before it can flash at its smaller size. The
  // screen-width overlay appears after its source is decoded, with no tween.
  if (_expandEpubImages) hideImageForOverlay(target);
  // Standalone illustrations are often wrapped in a link. Fit them too and
  // let reader taps turn the page instead of following the publisher link.
  var link = target.closest('a[href], a[*|href]');
  if (link) link.style.setProperty('pointer-events', 'none', 'important');

  // fitImagePage changes a small SVG's viewBox to centre it in a page-sized
  // canvas. Restore the publisher's viewBox before re-fitting after a setting
  // change, so toggling the option in either direction remains reversible.
  if (target !== image) {
    if (!_originalSvgImageViewBoxes.has(target)) {
      _originalSvgImageViewBoxes.set(target, {
        value: target.getAttribute('viewBox'),
        existed: target.hasAttribute('viewBox')
      });
    } else {
      var originalViewBox = _originalSvgImageViewBoxes.get(target);
      if (originalViewBox.existed) target.setAttribute('viewBox', originalViewBox.value);
      else target.removeAttribute('viewBox');
    }
  }

  var natural;
  if (target === image) {
    if (!image.complete) {
      image.addEventListener('load', function () { fitImagePage(contents); }, { once: true });
      return;
    }
    if (!image.naturalWidth) return; // broken
    natural = { w: image.naturalWidth, h: image.naturalHeight };
  } else {
    target.setAttribute('preserveAspectRatio', 'xMidYMid meet');
    if (!target.getAttribute('viewBox')) {
      var imageW = _svgLength(image.getAttribute('width'));
      var imageH = _svgLength(image.getAttribute('height'));
      if (imageW && imageH) target.setAttribute('viewBox', '0 0 ' + imageW + ' ' + imageH);
    }
    var box = target.viewBox && target.viewBox.baseVal;
    if (box && box.width) natural = { w: box.width, h: box.height };
  }

  var view = doc.defaultView;
  var W = rendition._layout.width || (view && view.innerWidth) || body.clientWidth;
  var H = rendition._layout.height || (view && view.innerHeight) || body.clientHeight;
  // The box is always the whole page (that box is what sizes the section);
  // a small picture keeps its size in the middle of it: object-fit none, or
  // for an svg a viewBox the page's size around the picture.
  var small = !_expandEpubImages && natural && natural.w < W / 3 && natural.h < H / 3;
  if (small && target !== image) {
    var vb = target.viewBox.baseVal;
    target.setAttribute('viewBox', [vb.x - (W - vb.width) / 2,
      vb.y - (H - vb.height) / 2, W, H].join(' '));
  }
  var mode = contents.writingMode();
  var style = {
    position: 'absolute',
    top: '0',
    width: W + 'px',
    height: H + 'px',
    'max-width': 'none',
    'max-height': 'none',
    margin: '0',
    padding: '0',
    border: '0',
    'object-fit': _expandEpubImages ? 'contain' : (small ? 'none' : 'contain'),
    'object-position': '50% 50%'
  };
  style[mode === 'vertical-rl' ? 'right' : 'left'] = '0';
  for (var prop in style) target.style.setProperty(prop, style[prop], 'important');
  // Positioned against the page itself, whatever wraps the image.
  var outer = target;
  for (var el = target.parentElement; el; el = el.parentElement) {
    el.style.setProperty('position', 'static', 'important');
    el.style.setProperty('transform', 'none', 'important');
    if (el.parentElement === body) outer = el;
  }
  // epub.js sizes a scroll-view strip from the body's top-level boxes, which
  // the positioned image leaves empty: the strip would be a few pixels long.
  // The box holding the image gets one screen along its block axis, and
  // keeps its children's margins inside (flow-root).
  if (_scrollView && outer !== target) {
    var across = mode.indexOf('vertical') === 0;
    outer.style.setProperty('display', 'flow-root', 'important');
    outer.style.setProperty('min-block-size', (across ? W : H) + 'px', 'important');
    outer.style.setProperty('margin', '0', 'important');
  }
  // Nothing on an image page is text: no selection loupe (iOS) while a
  // finger is held on it.
  body.style.setProperty('-webkit-user-select', 'none', 'important');
  body.style.setProperty('user-select', 'none', 'important');
  contents.expand();
}

function setExpandEpubImages(enabled) {
  _expandEpubImages = !!enabled;
  if (!rendition) return;
  rendition.getContents().forEach(function (contents) {
    fitImagePage(contents);
  });
  var location = rendition.location && rendition.location.start;
  if (location) updateImagePageOverlay(location.index);
  else hideImagePageOverlay();
}

function setTwoPageSpread(enabled) {
  if (!rendition) return;
  var mode = enabled === true ? 'auto' : 'none';
  rendition.spread(mode, 760);
  // Keep the axis-change code's source setting aligned with the live option.
  if (rendition._layout && rendition._layout.settings) {
    rendition._layout.settings.spread = mode;
  }
}

function hideImagePageOverlay() {
  var overlay = document.getElementById('imagePageOverlay');
  if (overlay) overlay.style.display = 'none';
  restoreOverlayHiddenImages();
}

function hideImageForOverlay(image) {
  if (!_overlayHiddenImages.has(image)) {
    _overlayHiddenImages.set(image, {
      value: image.style.getPropertyValue('visibility'),
      priority: image.style.getPropertyPriority('visibility')
    });
  }
  image.style.setProperty('visibility', 'hidden', 'important');
}

function restoreOverlayHiddenImages() {
  _overlayHiddenImages.forEach(function (previous, image) {
    if (previous.value) {
      image.style.setProperty('visibility', previous.value, previous.priority);
    } else {
      image.style.removeProperty('visibility');
    }
  });
  _overlayHiddenImages.clear();
}

function updateImagePageOverlay(sectionIndex) {
  var overlay = document.getElementById('imagePageOverlay');
  if (!overlay) return;
  if (!_expandEpubImages || !rendition || sectionIndex == null ||
      rendition._layout.name === 'pre-paginated') {
    hideImagePageOverlay();
    return;
  }

  var contents = rendition.getContents().find(function (entry) {
    return entry.sectionIndex === sectionIndex;
  });
  var body = contents && contents.document && contents.document.body;
  var images = body && body.querySelectorAll('img, svg image');
  if (!images || images.length !== 1 || /\S/.test(body.textContent)) {
    hideImagePageOverlay();
    return;
  }

  var image = images[0];
  var source;
  if (image.localName === 'img') {
    source = image.currentSrc || image.src;
  } else {
    var href = image.href && image.href.baseVal ||
      image.getAttributeNS('http://www.w3.org/1999/xlink', 'href') ||
      image.getAttribute('href');
    if (href) {
      try {
        source = new URL(href, contents.document.baseURI).href;
      } catch (_) {
        source = href;
      }
    }
  }
  if (!source) {
    hideImagePageOverlay();
    return;
  }

  hideImageForOverlay(image.localName === 'img' ? image : image.closest('svg'));
  overlay.onerror = hideImagePageOverlay;
  overlay.onload = function () {
    if (overlay.getAttribute('src') === source) overlay.style.display = 'block';
  };
  if (overlay.getAttribute('src') !== source) {
    overlay.style.display = 'none';
    overlay.setAttribute('src', source);
  } else if (overlay.complete && overlay.naturalWidth > 0) {
    overlay.style.display = 'block';
  }
}

// An svg length attribute in user units, or 0 when it is missing or relative.
function _svgLength(value) {
  if (!value || /%/.test(value)) return 0;
  return parseFloat(value) || 0;
}

// ── Image zoom ───────────────────────────────────────────────────────

// Under the 0.5 s at which WebKit's own long-press handling (and the
// WebView plugin's recognizer on iOS) can cancel the touch.
var IMAGE_LONG_PRESS_MS = 400;

// The image under (x, y) in [doc] when it is big enough to be worth zooming
// into (64 px both ways): an img, or the image inside an svg.
function zoomableImageAt(doc, x, y) {
  var el = doc.elementFromPoint(x, y);
  if (!el || !el.closest) return null;
  var image = el.closest('img');
  if (!image) {
    var svg = el.closest('svg');
    image = svg && svg.querySelector('image');
  }
  if (!image) return null;
  var r = image.getBoundingClientRect();
  var w = r.width, h = r.height;
  // What is painted, not the box: a filled page's img box is the whole page.
  if (image.localName === 'img' && image.naturalWidth) {
    var nw = image.naturalWidth, nh = image.naturalHeight;
    if (doc.defaultView.getComputedStyle(image).objectFit === 'none') {
      w = Math.min(w, nw);
      h = Math.min(h, nh);
    } else {
      var s = Math.min(w / nw, h / nh);
      w = nw * s;
      h = nh * s;
    }
  }
  return w >= 64 && h >= 64 ? image : null;
}

// [image] as Dart names it: its section's spine href and its place among
// the section's `img, svg image` elements. CSS background pages carry their
// original asset href with index 0 for native EPUB archive access.
function originalEpubAssetHref(href) {
  if (!href || !book) return href || null;
  // epub.js replaces archive members with blob/data URLs before they reach
  // the iframe. Keep the original OPF-relative member path so native tools
  // (image zoom, OCR, and seek previews) can read the same source image.
  // epub.js stores archive-member object URLs on Book.archive. Book.resources
  // creates the replacements, but does not own that URL cache.
  var cache = book.archive && book.archive.urlCache;
  if (cache) {
    var keys = Object.keys(cache);
    for (var i = 0; i < keys.length; i++) {
      if (cache[keys[i]] === href) return keys[i];
    }
  }
  return href;
}

function imageRef(contents, image, explicitHref) {
  var images = contents.document.querySelectorAll('img, svg image');
  var index = image ? Array.prototype.indexOf.call(images, image) : 0;
  var section = book.spine.get(contents.sectionIndex);
  if (index < 0 || !section) return null;
  var imageHref = explicitHref || (image &&
    (image.getAttribute('src') || image.getAttribute('href')));
  if (!imageHref && image && image.getAttributeNS) {
    imageHref = image.getAttributeNS('http://www.w3.org/1999/xlink', 'href');
  }
  return {
    href: section.href,
    index: index,
    imageHref: originalEpubAssetHref(imageHref),
    pageLike: false
  };
}

// Asks Dart to open the zoom viewer on [image].
function sendImageLongPress(contents, image) {
  var ref = imageRef(contents, image);
  if (!ref) return;
  console.log('[EPUB_BRIDGE] imageLongPressed ' + ref.href + ' #' + ref.index);
  callDart('imageLongPressed', ref);
}

// Images large enough to be an actual page, intersecting the visible EPUB
// viewport. Used by the reader quick action so OCR magnification does not
// require first discovering a hidden long-press gesture.
function getVisibleImageRefs() {
  if (!rendition || !book) return '[]';
  var candidates = [];
  var seen = Object.create(null);
  var location = currentStart();
  var currentSectionIndex = location ? location.index : null;
  var contentsList = rendition.getContents();
  contentsList.forEach(function (contents) {
    var doc = contents && contents.document;
    if (!doc) return;
    var isCurrentSection = currentSectionIndex != null &&
      contents.sectionIndex === currentSectionIndex;
    var frame = doc.defaultView && doc.defaultView.frameElement;
    var frameRect = frame && frame.getBoundingClientRect();
    var frameArea = frameRect && frameRect.width > 0 && frameRect.height > 0
      ? frameRect.width * frameRect.height
      : 0;
    var frameWidth = frameRect && frameArea > 0 ? Math.max(0,
      Math.min(frameRect.right, window.innerWidth) -
      Math.max(frameRect.left, 0)) : 0;
    var frameHeight = frameRect && frameArea > 0 ? Math.max(0,
      Math.min(frameRect.bottom, window.innerHeight) -
      Math.max(frameRect.top, 0)) : 0;
    var frameVisibleFraction = frameArea > 0
      ? (frameWidth * frameHeight) / frameArea
      : (isCurrentSection ? 1 : 0);
    // Android WebView can return no iframe element or stale frame bounds
    // while epub.js is laying out a spread. The current spine item is still
    // authoritative, so inspect its images instead of reporting no image.
    if (frameVisibleFraction <= 0 && !isCurrentSection) return;
    var width = doc.documentElement.clientWidth || doc.defaultView.innerWidth;
    var height = doc.documentElement.clientHeight || doc.defaultView.innerHeight;
    Array.prototype.forEach.call(
      doc.querySelectorAll('img, svg image'),
      function (image) {
        var rect = image.getBoundingClientRect();
        var style = doc.defaultView.getComputedStyle(image);
        if (style.display === 'none' || style.visibility === 'hidden' ||
            Number(style.opacity) === 0) return;
        var naturalWidth = image.naturalWidth || 0;
        var naturalHeight = image.naturalHeight || 0;
        var imageWidth = Math.max(rect.width, naturalWidth);
        var imageHeight = Math.max(rect.height, naturalHeight);
        if (imageWidth < 64 || imageHeight < 64) return;
        var intersectsDocument = rect.width > 0 && rect.height > 0 &&
          rect.right > 0 && rect.bottom > 0 &&
          rect.left < width && rect.top < height;
        if (!intersectsDocument && !isCurrentSection) return;
        var ref = imageRef(contents, image);
        if (!ref) return;
        ref.pageLike = rect.width * rect.height >= width * height * 0.12;
        var key = ref.href + '#' + ref.index;
        if (seen[key]) return;
        seen[key] = true;
        candidates.push({
          ref: ref,
          visibleArea: Math.max(1, rect.width * rect.height) *
            frameVisibleFraction
        });
      }
    );

    // Some fixed-layout manga EPUBs paint their page as a CSS background
    // instead of an img/SVG node. Those pages were visible in the reader but
    // invisible to both native image zoom/OCR and image-based seek previews.
    // Inspect background URLs in the current visible spine item as well.
    if (isCurrentSection) {
      Array.prototype.forEach.call(doc.querySelectorAll('*'), function (el) {
        var rect = el.getBoundingClientRect();
        if (rect.width < 64 || rect.height < 64) return;
        var style = doc.defaultView.getComputedStyle(el);
        if (style.display === 'none' || style.visibility === 'hidden' ||
            Number(style.opacity) === 0) return;
        var matches = style.backgroundImage.matchAll(
          /url\([\s]*(["']?)(.*?)\1[\s]*\)/g
        );
        for (var match of matches) {
          var href = originalEpubAssetHref(match[2]);
          if (!href || /^(?:linear|radial|conic)-gradient\(/i.test(href)) {
            continue;
          }
          var ref = imageRef(contents, null, href);
          if (!ref) continue;
          ref.pageLike = rect.width * rect.height >= width * height * 0.12;
          var key = ref.href + '#background:' + href;
          if (seen[key]) continue;
          seen[key] = true;
          candidates.push({
            ref: ref,
            visibleArea: rect.width * rect.height * frameVisibleFraction
          });
        }
      });
    }
  });
  candidates.sort(function (a, b) {
    return b.visibleArea - a.visibleArea;
  });
  return JSON.stringify(candidates.slice(0, 8).map(function (item) {
    return item.ref;
  }));
}

// ── Margins ──────────────────────────────────────────────────────────

function applyMargins() {
  // Shrink .epub-container to create visible margins around it.
  // The white space of #viewer around the smaller container acts as margins.
  // Using width/height instead of padding avoids the CSS overflow:hidden
  // padding-box clipping issue (overflow:hidden clips at the padding edge,
  // not the content edge, so padding-based margins let content bleed through).
  // epub.js Stage.size() reads container.clientWidth/clientHeight which
  // reflects the reduced dimensions, so pagination is correct.
  var styleEl = document.getElementById('marginStyle');
  if (!styleEl) return;
  // Scroll view text runs to the side edges; paginated content, including
  // standalone images, uses the user's saved reader margins.
  var h = _scrollView ? 0 : currentMargins.horizontal;
  var v = currentMargins.vertical;
  styleEl.textContent =
    '.epub-container {' +
    '  width: calc(100vw - ' + (h * 2) + 'px) !important;' +
    '  height: calc(100vh - ' + (v * 2) + 'px) !important;' +
    '  position: absolute !important;' +
    '  top: ' + v + 'px !important;' +
    '  left: ' + h + 'px !important;' +
    // Scroll view: no bounce or glow at the ends, so one more slide past
    // the end reaches the reader as a drag (it changes chapter).
    (_scrollView ? '  overscroll-behavior: none;' : '') +
    '}';
  console.log('[EPUB_BRIDGE] applyMargins container h=' + h + ' v=' + v);
}

function setMargins(horizontal, vertical) {
  currentMargins.horizontal = horizontal;
  currentMargins.vertical = vertical;
  console.log('[EPUB_BRIDGE] setMargins h=' + horizontal + ' v=' + vertical);

  // Update the container CSS rule
  applyMargins();

  // Trigger epub.js re-layout at current position: resize() clears the views
  // and re-displays the current location (Rendition.onResized).
  if (rendition && rendition.manager) {
    // Invalidate cached stage size so resize() recalculates with new padding
    rendition.manager._stageSize = undefined;
    rendition.resize();
  }
}

var LINE_SPACING_SELECTOR =
  'p, li, blockquote, h1, h2, h3, h4, h5, h6, pre, td, th, dt, dd, figcaption';

function applyLineSpacingToDoc(doc) {
  if (!doc || !doc.documentElement) return;
  var elements = [];
  if (doc.body) elements.push(doc.body);
  var blocks = doc.querySelectorAll(LINE_SPACING_SELECTOR);
  for (var i = 0; i < blocks.length; i++) elements.push(blocks[i]);

  if (_lineSpacingFactor === 1) {
    for (var r = 0; r < elements.length; r++) {
      var original = _lineSpacingOriginals.get(elements[r]);
      if (!original) continue;
      if (original.inlineValue) {
        elements[r].style.setProperty(
          'line-height', original.inlineValue, original.inlinePriority
        );
      } else {
        elements[r].style.removeProperty('line-height');
      }
      _lineSpacingOriginals.delete(elements[r]);
    }
    return;
  }

  // Read all untouched computed values first. Capturing them in a separate
  // pass prevents a parent's adjusted line-height from becoming a child's
  // baseline when both inherit from the publisher's stylesheet.
  var pending = [];
  for (var j = 0; j < elements.length; j++) {
    var element = elements[j];
    if (_lineSpacingOriginals.has(element)) continue;
    var computed = doc.defaultView.getComputedStyle(element);
    var computedHeight = parseFloat(computed.lineHeight);
    if (!Number.isFinite(computedHeight)) {
      computedHeight = (parseFloat(computed.fontSize) || 16) * 1.2;
    }
    pending.push({
      element: element,
      computedHeight: computedHeight,
      inlineValue: element.style.getPropertyValue('line-height'),
      inlinePriority: element.style.getPropertyPriority('line-height')
    });
  }
  for (var k = 0; k < pending.length; k++) {
    var item = pending[k];
    _lineSpacingOriginals.set(item.element, {
      computedHeight: item.computedHeight,
      inlineValue: item.inlineValue,
      inlinePriority: item.inlinePriority
    });
  }
  for (var m = 0; m < elements.length; m++) {
    var baseline = _lineSpacingOriginals.get(elements[m]);
    if (!baseline) continue;
    elements[m].style.setProperty(
      'line-height',
      (baseline.computedHeight * _lineSpacingFactor) + 'px',
      'important'
    );
  }
}

function _ensureImageAdjustmentsInDoc(doc) {
  var filterId = 'revooks-image-adjustment';
  var filter = doc.getElementById(filterId);
  if (filter) return filter;

  var svg = doc.createElementNS('http://www.w3.org/2000/svg', 'svg');
  svg.setAttribute('id', 'revooks-image-adjustment-defs');
  svg.setAttribute('aria-hidden', 'true');
  svg.setAttribute('width', '0');
  svg.setAttribute('height', '0');
  svg.style.cssText = 'position:absolute;width:0;height:0;overflow:hidden';
  var defs = doc.createElementNS('http://www.w3.org/2000/svg', 'defs');
  filter = doc.createElementNS('http://www.w3.org/2000/svg', 'filter');
  filter.setAttribute('id', filterId);
  filter.setAttribute('color-interpolation-filters', 'sRGB');

  var gamma = doc.createElementNS(
    'http://www.w3.org/2000/svg', 'feComponentTransfer'
  );
  gamma.setAttribute('in', 'SourceGraphic');
  gamma.setAttribute('result', 'gammaAdjusted');
  for (var channelIndex = 0; channelIndex < 3; channelIndex++) {
    var channel = ['R', 'G', 'B'][channelIndex];
    var gammaFunction = doc.createElementNS(
      'http://www.w3.org/2000/svg', 'feFunc' + channel
    );
    gammaFunction.setAttribute('type', 'gamma');
    gammaFunction.setAttribute('amplitude', '1');
    gammaFunction.setAttribute('exponent', '1');
    gammaFunction.setAttribute('offset', '0');
    gamma.appendChild(gammaFunction);
  }
  var alpha = doc.createElementNS('http://www.w3.org/2000/svg', 'feFuncA');
  alpha.setAttribute('type', 'identity');
  gamma.appendChild(alpha);
  filter.appendChild(gamma);

  var contrast = doc.createElementNS(
    'http://www.w3.org/2000/svg', 'feComponentTransfer'
  );
  contrast.setAttribute('in', 'gammaAdjusted');
  for (var contrastIndex = 0; contrastIndex < 3; contrastIndex++) {
    var contrastChannel = ['R', 'G', 'B'][contrastIndex];
    var contrastFunction = doc.createElementNS(
      'http://www.w3.org/2000/svg', 'feFunc' + contrastChannel
    );
    contrastFunction.setAttribute('type', 'linear');
    contrastFunction.setAttribute('slope', '1');
    contrastFunction.setAttribute('intercept', '0');
    contrast.appendChild(contrastFunction);
  }
  var contrastAlpha = doc.createElementNS(
    'http://www.w3.org/2000/svg', 'feFuncA'
  );
  contrastAlpha.setAttribute('type', 'identity');
  contrast.appendChild(contrastAlpha);
  filter.appendChild(contrast);
  defs.appendChild(filter);
  svg.appendChild(defs);
  (doc.body || doc.documentElement).appendChild(svg);

  var style = doc.createElement('style');
  style.id = 'revooks-image-adjustment-style';
  style.textContent =
    'img, svg image, video, canvas {' +
    'filter:url(#' + filterId + ') !important;' +
    '}';
  (doc.head || doc.documentElement).appendChild(style);
  return filter;
}

function applyImageAdjustmentsToDoc(doc) {
  if (!doc || !doc.documentElement) return;
  var filter = _ensureImageAdjustmentsInDoc(doc);
  var gamma = filter.firstElementChild;
  var contrast = filter.lastElementChild;
  var exponent = (1 / Math.max(0.5, Math.min(2.0, _imageGamma))).toString();
  var slope = Math.max(0.5, Math.min(1.8, _imageContrast));
  var intercept = ((1 - slope) * 0.5).toString();
  for (var i = 0; i < 3; i++) {
    gamma.children[i].setAttribute('exponent', exponent);
    contrast.children[i].setAttribute('slope', slope.toString());
    contrast.children[i].setAttribute('intercept', intercept);
  }
}

function setReaderLineSpacing(factor) {
  var parsed = Number(factor);
  _lineSpacingFactor = Number.isFinite(parsed)
    ? Math.max(0.7, Math.min(2.0, parsed))
    : 1.0;
  _renderedIframeDocs().forEach(applyLineSpacingToDoc);
  if (rendition && rendition.manager) {
    rendition.resize();
  }
}

function applyPageFormatToDoc(doc) {
  if (!doc || !doc.documentElement) return;
  var style = doc.getElementById('revooks-page-format-style');
  if (!_pageFormat.enabled ||
      (rendition && rendition._layout &&
       rendition._layout.name === 'pre-paginated')) {
    if (style) style.remove();
    return;
  }

  if (!style) {
    style = doc.createElement('style');
    style.id = 'revooks-page-format-style';
    (doc.head || doc.documentElement).appendChild(style);
  }

  var win = doc.defaultView;
  var body = doc.body || doc.documentElement;
  var writingMode = win && win.getComputedStyle
    ? win.getComputedStyle(body).writingMode || ''
    : '';
  var vertical = writingMode.indexOf('vertical') === 0 ||
    writingMode.indexOf('sideways') === 0;
  var width = Math.max(1, (win && win.innerWidth) ||
    doc.documentElement.clientWidth || 1);
  var height = Math.max(1, (win && win.innerHeight) ||
    doc.documentElement.clientHeight || 1);
  var charactersExtent = vertical ? height : width;
  var linesExtent = vertical ? width : height;
  var fontSize = charactersExtent / _pageFormat.charactersPerLine;
  var lineHeight = linesExtent / _pageFormat.linesPerPage;
  var safeFontSize = Math.max(8, Math.min(72, fontSize));
  // A requested grid can be physically too dense for the available viewport.
  // Never let the line box become shorter than its glyphs: WebKit then paints
  // adjacent Japanese lines on top of each other. Keep the requested line
  // height when possible, but enforce enough leading for the chosen font.
  var safeLineHeight = Math.max(safeFontSize * 1.2, lineHeight);
  safeLineHeight = Math.min(120, safeLineHeight);
  safeFontSize = Math.min(safeFontSize, safeLineHeight / 1.2);
  style.textContent =
    'html, body, body *:not(img):not(svg):not(video):not(canvas):not(audio) {' +
      'font-size:' + safeFontSize.toFixed(2) + 'px !important;' +
      'line-height:' + safeLineHeight.toFixed(2) + 'px !important;' +
    '}' +
    'body rt, body rp {' +
      'font-size:50% !important;' +
      'line-height:0.6 !important;' +
    '}' +
    'p {' +
      'text-indent:' + _pageFormat.indentCharacters + 'em !important;' +
      'margin-block-start:0 !important;' +
      'margin-block-end:0 !important;' +
    '}';
}

function setReaderPageFormat(config) {
  config = config || {};
  _pageFormat = {
    enabled: config.enabled === true,
    charactersPerLine: Math.max(10, Math.min(100,
      Math.round(Number(config.charactersPerLine) || 40))),
    linesPerPage: Math.max(6, Math.min(60,
      Math.round(Number(config.linesPerPage) || 18))),
    indentCharacters: Math.max(0, Math.min(4,
      Math.round(Number(config.indentCharacters) || 0)))
  };
  _renderedIframeDocs().forEach(applyPageFormatToDoc);
  if (rendition && rendition.manager) {
    rendition.manager._stageSize = undefined;
    rendition.resize();
  }
}

function setReaderImageAdjustments(contrast, gamma) {
  var parsedContrast = Number(contrast);
  var parsedGamma = Number(gamma);
  _imageContrast = Number.isFinite(parsedContrast)
    ? Math.max(0.5, Math.min(1.8, parsedContrast))
    : 1.0;
  _imageGamma = Number.isFinite(parsedGamma)
    ? Math.max(0.5, Math.min(2.0, parsedGamma))
    : 1.0;
  _renderedIframeDocs().forEach(applyImageAdjustmentsToDoc);
}

// ── Search ────────────────────────────────────────────────────────────

// The search in progress; searchBook() stops when a newer one replaces it.
var _searchId = 0;
var SEARCH_MAX_HITS = 500;
// Excerpt text either side of a match: little before, so the match shows
// early in a results line.
var SEARCH_BEFORE_CHARS = 12;
var SEARCH_AFTER_CHARS = 40;

// Searches the book for [query], one chapter at a time: each is parsed on
// its own and dropped before the next, so memory holds one chapter beyond
// what the reader shows. Sends Dart a searchProgress message per chapter
// ({id, searched, total, hits, toc}) and a last one ({id, done, capped}).
// A newer call ends this one (an empty query just stops it). Returns
// nothing: a returned promise logs an error on iOS (flutter_inappwebview).
function searchBook(id, query) {
  _searchId = id;
  _runSearch(id, foldForSearch(query));
}

async function _runSearch(id, needle) {
  var found = 0;
  try {
    await book.ready;
    // Linear chapters only, as locations: a jump into the others strands
    // the reader.
    var items = needle
      ? book.spine.spineItems.filter(function (item) { return item.linear; })
      : [];
    for (var i = 0; i < items.length && found < SEARCH_MAX_HITS; i++) {
      var hits = await _searchSection(items[i], needle, SEARCH_MAX_HITS - found);
      if (_searchId !== id) return;
      found += hits.length;
      callDart('searchProgress', {
        id: id,
        searched: i + 1,
        total: items.length,
        hits: hits,
        toc: hits.length ? _searchToc(hits[0].cfi) : null
      });
      // Let the page draw between chapters.
      await new Promise(function (resolve) { setTimeout(resolve, 0); });
      if (_searchId !== id) return;
    }
  } catch (e) {
    console.error('[EPUB_BRIDGE] search failed: ' + e);
  }
  if (_searchId === id) {
    callDart('searchProgress', {
      id: id,
      done: true,
      capped: found >= SEARCH_MAX_HITS
    });
  }
}

// One chapter's matches (see _searchDocument); none when it can't be read.
async function _searchSection(item, needle, limit) {
  try {
    // Never item.load()/unload(): the section caches its document, and an
    // unload clears a load the reader or locations has in flight. The
    // document book.load() parses for us alone is freed once this returns.
    var doc = item.document ||
      await _withTimeout(book.load(item.url), 10000);
    return _searchDocument(doc, item, needle, limit);
  } catch (e) {
    console.warn('[EPUB_BRIDGE] search: skipping section ' + item.index +
      ': ' + (e && e.message || e));
    return [];
  }
}

// ponytail: a chapter whose zip entry never settles (a corrupt archive) is
// skipped after [ms]; its parse may still finish in the background.
function _withTimeout(promise, ms) {
  var timer;
  return Promise.race([
    promise,
    new Promise(function (resolve, reject) {
      timer = setTimeout(function () { reject(new Error('timed out')); }, ms);
    })
  ]).finally(function () {
    // Pending, the timer would keep the parsed chapter reachable until it
    // fired: every chapter of the last 10 s alive at once.
    clearTimeout(timer);
  });
}

function _searchToc(cfi) {
  try {
    return tocPlacement(cfi);
  } catch (e) {
    return null;
  }
}

// Folds text for matching one UTF-16 unit for one, so an index into the
// folded text is an index into the original: full-width ASCII to ASCII,
// the ideographic space to a space, ASCII letters to lowercase.
function foldForSearch(text) {
  return text.replace(/[\uFF01-\uFF5E\u3000A-Z]/g, function (c) {
    var code = c.charCodeAt(0);
    if (code === 0x3000) return ' ';
    if (code > 0xFF00) code -= 0xFEE0;
    return String.fromCharCode(code).toLowerCase();
  });
}

// The matches of [needle] (folded) in [doc], a chapter of [section], at
// most [limit]: {cfi, before, match, after}. Ruby readings are not text
// here, so a word split by ruby matches as it reads and its furigana never
// does; neither do script and style contents.
function _searchDocument(doc, section, needle, limit) {
  var body = doc.body || doc.getElementsByTagName('body')[0];
  if (!body) return [];
  var nodes = [];
  var starts = [];
  var parts = [];
  var length = 0;
  var walker = doc.createTreeWalker(body, NodeFilter.SHOW_TEXT, null, false);
  var node;
  while ((node = walker.nextNode())) {
    var value = node.nodeValue;
    var parent = node.parentNode.localName;
    if (!/\S/.test(value) || parent === 'script' || parent === 'style' ||
        isInRubyAnnotation(node, body)) {
      continue;
    }
    nodes.push(node);
    starts.push(length);
    parts.push(value);
    length += value.length;
  }
  var text = parts.join('');
  var folded = foldForSearch(text);
  var hits = [];
  // Matches come in text order, so the nodes they start and end in only
  // move forward.
  var first = 0;
  var last = 0;
  var at = folded.indexOf(needle);
  while (at !== -1 && hits.length < limit) {
    var end = at + needle.length;
    while (first + 1 < nodes.length && starts[first + 1] <= at) first++;
    if (last < first) last = first;
    while (last + 1 < nodes.length && starts[last + 1] < end) last++;
    var range = doc.createRange();
    range.setStart(nodes[first], at - starts[first]);
    range.setEnd(nodes[last], end - starts[last]);
    hits.push({
      cfi: section.cfiFromRange(range),
      before: _excerpt(text, at - SEARCH_BEFORE_CHARS, at),
      match: text.slice(at, end),
      after: _excerpt(text, end, end + SEARCH_AFTER_CHARS)
    });
    at = folded.indexOf(needle, end);
  }
  return hits;
}

// text[from, to) with its whitespace collapsed, widened rather than cut
// through a surrogate pair.
function _excerpt(text, from, to) {
  from = Math.max(0, from);
  to = Math.min(text.length, to);
  if (from > 0 && /[\uDC00-\uDFFF]/.test(text.charAt(from))) from--;
  if (to < text.length && /[\uDC00-\uDFFF]/.test(text.charAt(to))) to++;
  return text.slice(from, to).replace(/\s+/g, ' ');
}

// Shows a search hit (a range CFI from searchBook) and marks it for a
// moment.
function showSearchHit(cfi, text) {
  _displayCfi(cfi).then(function () {
    if (!_markWord(cfi, text)) return;
    setTimeout(function () {
      if (_currentWordHighlightCfi === cfi) clearWordHighlight();
    }, 2500);
  });
}

// ── Annotations ───────────────────────────────────────────────────────

// Each CFI as the reader writes one now, found in the displayed section, or
// null. A bookmark saved while generated furigana still counted in CFIs
// (before the epub.js hasFurigana() patch) never equals the current
// location's CFI as stored; found and written again, it does, so the
// bookmark icon still shows it.
function normalizeCfis(cfis) {
  var contents = rendition ? rendition.getContents() : [];
  return JSON.stringify(cfis.map(function (cfi) {
    try {
      var parsed = new ePub.CFI(cfi);
      for (var i = 0; i < contents.length; i++) {
        if (contents[i].sectionIndex !== parsed.spinePos) continue;
        var range = parsed.toRange(contents[i].document);
        return range ? contents[i].cfiFromRange(range) : null;
      }
    } catch (e) {
      console.log('[EPUB_BRIDGE] normalizeCfis failed:', e);
    }
    return null;
  }));
}

// text is the highlight's saved text, which picks the reading of its CFI
// while generated furigana is on the page (epub.js EpubCFI.textRange()).
function addHighlight(cfi, color, opacity, text) {
  if (!rendition) return;
  rendition.annotations.highlight(
    cfi, { text: text || '' },
    function () {},
    'epub-highlight',
    { 'fill': color || 'yellow', 'fill-opacity': opacity || '0.3' }
  );
}

function removeHighlight(cfi) {
  if (!rendition) return;
  rendition.annotations.remove(cfi, 'highlight');
}

// The CFI (as passed to addHighlight) of the reader's highlight drawn under
// (x, y), a point in contents' viewport, or null; never the tapped-word
// mark. Hit-tested here because epub.js's mark callbacks fire on touchstart
// (a swipe too) and on click, after touchend already sent the tap to Dart.
function highlightAtPoint(contents, x, y) {
  if (!rendition) return null;
  var annotations = rendition.annotations;
  var hashes = annotations._annotationsAt(contents.sectionIndex) || [];
  // Newest first: the one drawn on top.
  for (var i = hashes.length - 1; i >= 0; i--) {
    var a = annotations._annotations[hashes[i]];
    if (!a || a.type !== 'highlight' || !a.mark ||
        a.cfiRange === _currentWordHighlightCfi) {
      continue;
    }
    var rects = a.mark.range.getClientRects();
    for (var j = 0; j < rects.length; j++) {
      var r = rects[j];
      if (x >= r.left && x < r.right && y >= r.top && y < r.bottom) {
        return a.cfiRange;
      }
    }
  }
  return null;
}

function addUnderline(cfi) {
  if (!rendition) return;
  rendition.annotations.underline(cfi, {}, function () {}, 'epub-underline');
}

function removeUnderline(cfi) {
  if (!rendition) return;
  rendition.annotations.remove(cfi, 'underline');
}

// ── Selection ─────────────────────────────────────────────────────────

function clearSelection() {
  if (!rendition) return;
  try {
    rendition.getContents().forEach(function (contents) {
      try {
        var sel = contents.window.getSelection();
        if (sel) sel.removeAllRanges();
      } catch (e) { /* ignore */ }
    });
  } catch (e) { /* ignore */ }
  hasSelection = false;
  callDart('selectionCleared');
}

function getSelectionState() {
  return hasSelection;
}

function expandToSentence() {
  if (!rendition) return;
  try {
    var contentsArr = rendition.getContents();
    if (contentsArr && contentsArr.length > 0) {
      var contents = contentsArr[0];
      var doc = contents.document;
      expandSelectionToSentence(doc, contents);
    }
  } catch (e) {
    console.error('[EPUB_BRIDGE] expandToSentence error:', e);
  }
}

// ── Text extraction ───────────────────────────────────────────────────

function getCurrentPageText() {
  if (!rendition || !rendition.location) return;
  var startCfi = rendition.location.start.cfi;
  var endCfi = rendition.location.end ? rendition.location.end.cfi : startCfi;
  getTextFromCfi(startCfi, endCfi);
}

function getTextFromCfi(startCfi, endCfi) {
  if (!book) return;
  book.getRange(startCfi + ',' + endCfi).then(function (range) {
    var text = range ? range.toString() : '';
    callDart('pageText', { text: text, startCfi: startCfi, endCfi: endCfi });
  }).catch(function () {
    callDart('pageText', { text: '', startCfi: startCfi, endCfi: endCfi });
  });
}

// A range's text without ruby annotations: the <rt> readings (furigana,
// injected or the book's own) and the <rp> fallback parentheses.
function textWithoutRuby(range) {
  var frag = range.cloneContents();
  var ruby = frag.querySelectorAll('rt, rp');
  for (var i = 0; i < ruby.length; i++) {
    ruby[i].parentNode.removeChild(ruby[i]);
  }
  return frag.textContent || '';
}

function reportPageChars(startCfi, endCfi, pageKey, screens) {
  if (!book || !startCfi || !endCfi) return;
  var requestId = ++_pageCharsRequestId;
  book.getRange(startCfi + ',' + endCfi).then(function (range) {
    if (!range || requestId !== _pageCharsRequestId) return;
    var text = textWithoutRuby(range).replace(/\s+/g, '');
    callDart('pageChars', {
      count: Array.from(text).length,
      pageKey: pageKey,
      screens: screens
    });
  }).catch(function () {});
}

// Scrolled EPUB locations overlap. Count only text from the prior viewport's
// end to this viewport's end, so moving through the same text does not inflate
// the local reading-volume statistic.
function reportNewScrollChars(startCfi, endCfi) {
  if (!endCfi || endCfi === _scrollCountedEnd) return;
  var rangeStart = _scrollCountedEnd || startCfi;
  _scrollCountedEnd = endCfi;
  reportPageChars(rangeStart, endCfi, null, 1);
}

// ── Scroll view ───────────────────────────────────────────────────────

// Where the strip stands along its scroll axis. Right-to-left containers
// report scrollLeft as 0 at the start going negative ("negative" scroll
// type, current Chromium and WebKit) or as the maximum at the start
// ("default"); both become a distance from the start.
function scrollEdges() {
  var manager = rendition && rendition.manager;
  var container = manager && manager.container;
  if (!container) return null;
  var axis = manager.settings.axis;
  var dir = manager.settings.direction;
  var pos, max;
  if (axis === 'vertical') {
    pos = container.scrollTop;
    max = container.scrollHeight - container.clientHeight;
  } else {
    pos = container.scrollLeft;
    max = container.scrollWidth - container.clientWidth;
    if (dir === 'rtl') {
      pos = manager.settings.rtlScrollType === 'default' ? max - pos : -pos;
    }
  }
  return { axis: axis, dir: dir, atStart: pos <= 1, atEnd: pos >= max - 1 };
}

// Blank space after a vertical chapter's last line, so the end of the strip
// doesn't leave that line against the screen edge (there are no side
// margins in scroll view). padding-block-end is the left side in
// vertical-rl, and the strip covers the whole document ([MEKURU PATCH] in
// IframeView.expand()). Horizontal text keeps the vertical margin below it,
// and image-only sections get none, so an illustration still fits a screen.
var SCROLL_END_SPACE = '2em';

function addScrollEndSpace(contents) {
  var body = contents.document.body;
  if (!body || !body.textContent.trim()) return;
  var mode = contents.window.getComputedStyle(body).writingMode || '';
  if (mode.indexOf('vertical') !== 0) return;
  body.style.setProperty('padding-block-end', SCROLL_END_SPACE, 'important');
}

// Opens the strip at its end (going back into the previous chapter) and
// keeps it there while the chapter settles (epub.js pinScroll()). The pin's
// scrolls are silent, so the new place is reported directly.
function pinScrollEnd() {
  var manager = rendition.manager;
  var view = manager.views.last();
  if (!view) return;
  manager.pinScroll(view, function () {
    var container = manager.container;
    // The strip's length along either axis is at most this.
    scrollStrip(container.scrollWidth + container.scrollHeight, true);
    rendition.reportLocation();
  });
}

// The reader is taking over (a touch, a page turn, a jump): stop holding a
// position in place (epub.js pinScroll()).
function unpinScroll() {
  if (rendition && rendition.manager) rendition.manager.unpinScroll();
}

function setReaderPageTurnAnimation(animation) {
  _pageTurnAnimation = ['current', 'fade', 'slide'].indexOf(animation) >= 0
    ? animation
    : 'current';
  _pageTurnAnimationPending = false;
}

// Apply effects only after an intentional page turn has relocated. This
// leaves initial display, seeking, resize, and continuous scrolling alone.
function _animateRelocatedPage(location) {
  if (!_pageTurnAnimationPending) return;
  _pageTurnAnimationPending = false;
  if (_pageTurnAnimation === 'current' || _scrollView || !rendition) return;
  var contentsList = rendition.getContents();
  var contents = contentsList.find(function (item) {
    return item.sectionIndex === location.start.index;
  }) || contentsList[0];
  var root = contents && contents.document && contents.document.documentElement;
  if (!root || typeof root.animate !== 'function') return;

  // Animate the actual iframe shown by epub.js. Animating the inner document
  // root was unreliable on Android WebView because its frame is separately
  // composited; the page could move underneath while the effect was invisible.
  var frames = contentsList.map(function (item) {
    return item.document && item.document.defaultView &&
      item.document.defaultView.frameElement;
  }).filter(function (frame) {
    if (!frame || typeof frame.animate !== 'function') return false;
    var rect = frame.getBoundingClientRect();
    return rect.width > 0 && rect.height > 0 &&
      rect.right > 0 && rect.bottom > 0 &&
      rect.left < window.innerWidth && rect.top < window.innerHeight;
  });
  if (!frames.length) frames = [root];

  if (_pageTurnAnimation === 'fade') {
    frames.forEach(function (frame) {
      frame.animate(
        [{ opacity: 0.12 }, { opacity: 1 }],
        { duration: 260, easing: 'ease-out' }
      );
    });
    return;
  }

  var managerSettings = rendition.manager && rendition.manager.settings;
  var rtl = managerSettings && managerSettings.direction === 'rtl';
  var vertical = managerSettings && managerSettings.axis === 'vertical';
  var offset = (vertical ? 1 : (rtl ? -1 : 1)) *
    _pageTurnAnimationSign * 52;
  var startTranslate = vertical ? '0 ' + offset + 'px' : offset + 'px 0';
  frames.forEach(function (frame) {
    // `translate` is independent of epub.js's transform used to position its
    // iframe, so the slide effect composes with page layout instead of
    // overwriting it.
    frame.animate(
      [
        { opacity: 0.45, translate: startTranslate },
        { opacity: 1, translate: '0 0' }
      ],
      { duration: 320, easing: 'cubic-bezier(0.22, 1, 0.36, 1)' }
    );
  });
}

// Moves the strip `px` forward along its scroll axis (back when negative).
// epub.js's scrollBy flips the sign for right-to-left text, browsers clamp
// at the ends, and (unless [silent]) the scroll event reports the new
// location.
function scrollStrip(px, silent) {
  var manager = rendition.manager;
  if (manager.settings.axis === 'vertical') {
    manager.scrollBy(0, px, silent);
  } else {
    manager.scrollBy(px, 0, silent);
  }
}

// Slowly advances the EPUB scroll strip. Page mode is left to the reader's
// normal navigation; Dart switches to scroll view when this is enabled.
function setReaderAutoScroll(enabled) {
  _autoScrollEnabled = !!enabled;
  if (_autoScrollTimer !== null) {
    clearInterval(_autoScrollTimer);
    _autoScrollTimer = null;
  }
  if (!_autoScrollEnabled || !_scrollView || !rendition || !rendition.manager) {
    return;
  }
  var lastTick = Date.now();
  _autoScrollTimer = setInterval(function () {
    if (!_autoScrollEnabled || !_scrollView || !rendition || !rendition.manager) {
      clearInterval(_autoScrollTimer);
      _autoScrollTimer = null;
      return;
    }
    var now = Date.now();
    var elapsed = Math.min(100, now - lastTick);
    lastTick = now;
    // About 24 CSS pixels per second; progress events keep the position bar
    // and reading-position persistence in sync with the moving strip.
    scrollStrip(24 * elapsed / 1000);
  }, 100);
}

// One screen along the strip's scroll axis, for edge taps.
function screenLength() {
  var manager = rendition.manager;
  var container = manager.container;
  return manager.settings.axis === 'vertical' ? container.clientHeight : container.clientWidth;
}

// ── Link-at-point detection ───────────────────────────────────────────

function getLinkAtPoint(clientX, clientY, doc) {
  try {
    var el = doc.elementFromPoint(clientX, clientY);
    while (el) {
      if (el.tagName === 'A' && el.hasAttribute('href')) return el;
      el = el.parentElement;
    }
    return null;
  } catch (e) {
    return null;
  }
}

// ── Word-at-point detection ───────────────────────────────────────────

// How far (CSS px) outside a character's box a tap still counts as on it.
var TAP_SLOP_PX = 8;

// How far the point lies outside the box of the character of text node
// `node` at `index` (0 inside it); Infinity when that character has no box
// (no such index, or collapsed white space).
function distanceToChar(node, index, x, y) {
  if (index < 0 || index >= node.length) return Infinity;
  var range = node.ownerDocument.createRange();
  range.setStart(node, index);
  range.setEnd(node, index + 1);
  var rect = range.getBoundingClientRect();
  if (!rect || !rect.width || !rect.height) return Infinity;
  return Math.max(rect.left - x, x - rect.right, rect.top - y, y - rect.bottom, 0);
}

function getTextAtPoint(clientX, clientY, doc) {
  try {
    var range = doc.caretRangeFromPoint(clientX, clientY);
    if (!range) return null;

    var node = range.startContainer;
    var offset = range.startOffset;

    // Must be a text node
    if (node.nodeType !== 3) return null;

    // caretRangeFromPoint snaps to the nearest caret position even far from
    // any text, so the tap must be on a character beside it: the one after
    // the caret (tapped in its first half) or before it (its second half).
    // Boxes are screen rectangles, so this holds in every writing mode.
    var after = distanceToChar(node, offset, clientX, clientY);
    var before = distanceToChar(node, offset - 1, clientX, clientY);
    if (Math.min(after, before) > TAP_SLOP_PX) return null;
    if (before < after) offset -= 1;

    // In the furigana (or its brackets): use the ruby's base text.
    if (isInRubyAnnotation(node, null)) {
      var ruby = node.parentElement.closest('ruby');
      var baseNode = ruby ? rubyBaseNode(ruby) : null;
      if (baseNode) {
        node = baseNode;
        offset = Math.min(offset, node.textContent.length - 1);
        if (offset < 0) offset = 0;
      }
    }

    // Find the nearest block-level ancestor
    var blockTags = ['P', 'DIV', 'LI', 'TD', 'TH', 'BLOCKQUOTE', 'SECTION',
                     'ARTICLE', 'H1', 'H2', 'H3', 'H4', 'H5', 'H6', 'BODY'];
    var block = node.parentElement;
    while (block && blockTags.indexOf(block.tagName) === -1) {
      block = block.parentElement;
    }
    if (!block) block = doc.body;

    // Collect full text content and compute character offset
    // by walking text nodes in document order
    var walker = doc.createTreeWalker(block, NodeFilter.SHOW_TEXT, null, false);
    var charOffset = 0;
    var foundTarget = false;
    var current;

    while ((current = walker.nextNode())) {
      // Skip text nodes inside <rt> elements (furigana)
      if (isInRubyAnnotation(current, block)) continue;

      if (current === node) {
        charOffset += offset;
        foundTarget = true;
        break;
      }
      charOffset += current.textContent.length;
    }

    if (!foundTarget) return null;

    // Store block reference for later highlighting
    _lastTappedBlock = block;
    _lastTappedDoc = doc;

    // The raw offset within the block text (before any trimming)
    var blockCharOffset = charOffset;

    // Build surrounding text (excluding <rt> content)
    var surroundingText = getBlockTextWithoutRt(block);

    // Limit to ~500 characters around the tap point
    var maxLen = 500;
    if (surroundingText.length > maxLen) {
      var sentenceDelimiters = '\u3002\uff01\uff1f\n';
      var start = Math.max(0, charOffset - Math.floor(maxLen / 2));
      var end = Math.min(surroundingText.length, charOffset + Math.floor(maxLen / 2));

      // Try to snap to sentence boundaries
      for (var s = start; s > Math.max(0, start - 100); s--) {
        if (sentenceDelimiters.indexOf(surroundingText[s]) !== -1) {
          start = s + 1;
          break;
        }
      }
      for (var e = end; e < Math.min(surroundingText.length, end + 100); e++) {
        if (sentenceDelimiters.indexOf(surroundingText[e]) !== -1) {
          end = e + 1;
          break;
        }
      }

      charOffset = charOffset - start;
      surroundingText = surroundingText.substring(start, end);
    }

    var tappedChar = charOffset < surroundingText.length
        ? surroundingText[charOffset]
        : '';

    // If the resolved character is empty or whitespace, the tap landed on
    // blank space (caretRangeFromPoint snaps to the nearest text node even
    // when tapping far from any text).  Treat this as "no text at point".
    if (!tappedChar || !tappedChar.trim()) return null;

    return {
      surroundingText: surroundingText,
      charOffset: charOffset,
      blockCharOffset: blockCharOffset,
      tappedChar: tappedChar
    };
  } catch (e) {
    console.error('[EPUB_BRIDGE] getTextAtPoint error:', e);
    return null;
  }
}

function getBlockTextWithoutRt(block) {
  var text = '';
  var walker = block.ownerDocument.createTreeWalker(
    block, NodeFilter.SHOW_TEXT, null, false
  );
  var current;
  while ((current = walker.nextNode())) {
    if (!isInRubyAnnotation(current, block)) text += current.textContent;
  }
  return text;
}

// Whether [node] sits in a ruby annotation below [root] (null: anywhere):
// the furigana in <rt>, or the <rp> brackets shown where ruby isn't
// supported. Text lookups skip both, so brackets never reach MeCab.
function isInRubyAnnotation(node, root) {
  var p = node.parentElement;
  while (p && p !== root) {
    // localName: lowercase in XHTML documents too, unlike tagName.
    if (p.localName === 'rt' || p.localName === 'rp') return true;
    p = p.parentElement;
  }
  return false;
}

// The base text of [ruby]: its first text outside the annotation, written
// directly in <ruby> or inside <rb>.
function rubyBaseNode(ruby) {
  var walker = ruby.ownerDocument.createTreeWalker(
    ruby, NodeFilter.SHOW_TEXT, null, false
  );
  var current;
  while ((current = walker.nextNode())) {
    if (current.textContent.trim().length > 0 &&
        !isInRubyAnnotation(current, ruby)) {
      return current;
    }
  }
  return null;
}

// ── Word highlighting ─────────────────────────────────────────────────

function highlightWordInBlock(blockCharStart, wordLength) {
  try {
    // Clear any previous word highlight
    clearWordHighlight();

    if (!_lastTappedBlock || !_lastTappedDoc) {
      console.warn('[EPUB_BRIDGE] highlightWordInBlock: no stored block');
      return;
    }
    if (!rendition) return;

    var block = _lastTappedBlock;
    var doc = _lastTappedDoc;

    // Walk text nodes (skipping <rt>) to find the Range for the word
    var walker = doc.createTreeWalker(block, NodeFilter.SHOW_TEXT, null, false);
    var runningOffset = 0;
    var startNode = null, startOffset = 0;
    var endNode = null, endOffset = 0;
    var current;
    var wordEnd = blockCharStart + wordLength;

    while ((current = walker.nextNode())) {
      // Skip <rt> text nodes
      if (isInRubyAnnotation(current, block)) continue;

      var nodeLen = current.textContent.length;
      var nodeEnd = runningOffset + nodeLen;

      // Find start node
      if (!startNode && blockCharStart >= runningOffset && blockCharStart < nodeEnd) {
        startNode = current;
        startOffset = blockCharStart - runningOffset;
      }

      // Find end node
      if (!endNode && wordEnd > runningOffset && wordEnd <= nodeEnd) {
        endNode = current;
        endOffset = wordEnd - runningOffset;
      }

      runningOffset = nodeEnd;
      if (startNode && endNode) break;
    }

    if (!startNode || !endNode) {
      console.warn('[EPUB_BRIDGE] highlightWordInBlock: could not find text nodes');
      return;
    }

    // Create a Range spanning the word
    var range = doc.createRange();
    range.setStart(startNode, startOffset);
    range.setEnd(endNode, endOffset);

    // Convert Range to CFI using epub.js contents
    var contents = rendition.getContents();
    if (contents && contents.length > 0) {
      var cfi = contents[0].cfiFromRange(range);
      if (cfi) {
        _markWord(cfi);
        console.log('[EPUB_BRIDGE] highlighted word CFI: ' + cfi);
      }
    }
  } catch (e) {
    console.error('[EPUB_BRIDGE] highlightWordInBlock error:', e);
  }
}

// Marks [cfi] in the word-highlight slot (the tapped word, a search hit)
// and says whether it did: not over the reader's own highlight of that very
// range, which clearing the slot would remove. [text] as for addHighlight.
function _markWord(cfi, text) {
  clearWordHighlight();
  if (!rendition ||
      rendition.annotations._annotations[encodeURI(cfi + 'highlight')]) {
    return false;
  }
  addHighlight(cfi, '#4FC3F7', '0.4', text);
  _currentWordHighlightCfi = cfi;
  return true;
}

function clearWordHighlight() {
  if (_currentWordHighlightCfi) {
    try {
      removeHighlight(_currentWordHighlightCfi);
    } catch (e) { /* ignore */ }
    _currentWordHighlightCfi = null;
  }
}

// ── Sentence expansion (long-press) ──────────────────────────────
//
// Called by the 1-second long-press timer. At this point the browser
// has already selected a word (~500ms native long-press). This function
// expands the selection to full sentence boundaries using the word
// selection's anchor as the reference point.

function expandSelectionToSentence(doc, contents) {
  try {
    var sel = contents.window.getSelection();
    if (!sel || sel.rangeCount === 0) return;

    // Use the anchor of the current selection as the expansion point
    var node = sel.anchorNode;
    var offset = sel.anchorOffset;

    if (!node || node.nodeType !== 3) return;

    // In the furigana (or its brackets): use the ruby's base text.
    if (isInRubyAnnotation(node, null)) {
      var ruby = node.parentElement.closest('ruby');
      var baseNode = ruby ? rubyBaseNode(ruby) : null;
      if (baseNode) {
        node = baseNode;
        offset = Math.min(offset, node.textContent.length - 1);
        if (offset < 0) offset = 0;
      }
    }

    // Find block-level ancestor
    var blockTags = ['P', 'DIV', 'LI', 'TD', 'TH', 'BLOCKQUOTE', 'SECTION',
                     'ARTICLE', 'H1', 'H2', 'H3', 'H4', 'H5', 'H6', 'BODY'];
    var block = node.parentElement;
    while (block && blockTags.indexOf(block.tagName) === -1) {
      block = block.parentElement;
    }
    if (!block) block = doc.body;

    // Get block text (excluding furigana) and find character offset
    var blockText = getBlockTextWithoutRt(block);
    var walker = doc.createTreeWalker(block, NodeFilter.SHOW_TEXT, null, false);
    var charOffset = 0;
    var foundTarget = false;
    var current;
    while ((current = walker.nextNode())) {
      if (isInRubyAnnotation(current, block)) continue;
      if (current === node) {
        charOffset += offset;
        foundTarget = true;
        break;
      }
      charOffset += current.textContent.length;
    }
    if (!foundTarget) return;

    // Expand to sentence boundaries
    var sentenceDelimiters = '\u3002\uff01\uff1f.!?\n';
    var sentStart = charOffset;
    var sentEnd = charOffset;

    while (sentStart > 0) {
      if (sentenceDelimiters.indexOf(blockText[sentStart - 1]) !== -1) break;
      sentStart--;
    }
    while (sentEnd < blockText.length) {
      if (sentenceDelimiters.indexOf(blockText[sentEnd]) !== -1) {
        sentEnd++; // include the delimiter
        break;
      }
      sentEnd++;
    }

    var sentenceText = blockText.substring(sentStart, sentEnd).trim();
    if (!sentenceText) return;

    // Walk text nodes to find DOM positions for sentence boundaries
    walker = doc.createTreeWalker(block, NodeFilter.SHOW_TEXT, null, false);
    var runningOffset = 0;
    var startNode = null, startOff = 0;
    var endNode = null, endOff = 0;

    while ((current = walker.nextNode())) {
      if (isInRubyAnnotation(current, block)) continue;

      var nodeLen = current.textContent.length;
      var nodeEnd = runningOffset + nodeLen;

      if (!startNode && sentStart >= runningOffset && sentStart < nodeEnd) {
        startNode = current;
        startOff = sentStart - runningOffset;
      }
      if (!endNode && sentEnd > runningOffset && sentEnd <= nodeEnd) {
        endNode = current;
        endOff = sentEnd - runningOffset;
      }

      runningOffset = nodeEnd;
      if (startNode && endNode) break;
    }

    if (!startNode || !endNode) return;

    // Replace the word selection with the full sentence selection.
    var sentenceRange = doc.createRange();
    sentenceRange.setStart(startNode, startOff);
    sentenceRange.setEnd(endNode, endOff);
    sel.removeAllRanges();
    sel.addRange(sentenceRange);

    var cfi = null;
    var contentsArr = rendition.getContents();
    if (contentsArr && contentsArr.length > 0) {
      try {
        cfi = contentsArr[0].cfiFromRange(sentenceRange);
      } catch (e) {
        console.warn('[EPUB_BRIDGE] cfiFromRange failed for sentence:', e);
      }
    }

    var clientRect = sentenceRange.getBoundingClientRect();
    var iframe = contents.document.defaultView.frameElement;
    var iframeRect = iframe.getBoundingClientRect();
    var ww = window.innerWidth;
    var wh = window.innerHeight;
    var normalizedRect = {
      left: (iframeRect.left + clientRect.left) / ww,
      top: (iframeRect.top + clientRect.top) / wh,
      width: clientRect.width / ww,
      height: clientRect.height / wh
    };

    hasSelection = true;
    console.log('[EPUB_BRIDGE] long-press sentence expanded: "' +
      sentenceText.substring(0, 40) + '..."');
    callDart('sentenceSelected', {
      cfi: cfi || '',
      text: sentenceText,
      rect: normalizedRect
    });
  } catch (e) {
    console.error('[EPUB_BRIDGE] expandSelectionToSentence error:', e);
  }
}

// ── Snap to last page (for backward navigation) ──────────────────

/**
 * After navigating to a previous section via rendition.display(),
 * scroll to the LAST page of that section.
 *
 * The core problem: epub.js paginates using CSS columns but
 * scrollHeight/scrollWidth may be inaccurate when images haven't
 * loaded yet (the browser reports a smaller scroll dimension).
 * Instead of relying on scrollHeight, we use the page count from
 * epub.js's location data: offset = (totalPages - 1) * delta.
 *
 * This function is called after a rAF + setTimeout so the browser
 * has had at least one frame to lay out the new section.
 */
function snapToLastPage(caller) {
  if (!rendition || !rendition.manager) {
    console.log('[EPUB_BRIDGE] ' + caller + ' snapToLastPage: no manager');
    return;
  }

  var manager = rendition.manager;
  var views = manager.views;
  if (!views || !views._views || views._views.length === 0) {
    console.log('[EPUB_BRIDGE] ' + caller + ' snapToLastPage: no views');
    return;
  }

  var view = views._views[views._views.length - 1];
  var container = manager.container;
  var layout = rendition.settings;
  var axis = manager.settings.axis;
  var dir = manager.settings.direction;

  // Get delta (scroll distance per page) from the layout
  var delta = manager.layout ? manager.layout.delta : 0;
  if (!delta || delta <= 0) {
    console.log('[EPUB_BRIDGE] ' + caller + ' snapToLastPage: delta=' + delta + ', cannot snap');
    return;
  }

  // Helper: perform the actual snap using page-count-based offset.
  // This avoids the scrollHeight inaccuracy with unloaded images.
  function doSnap() {
    // Re-read scroll dimensions after images may have loaded
    var scrollDim, offsetDim, totalPages, offset;

    if (axis === 'vertical') {
      scrollDim = container.scrollHeight;
      offsetDim = container.offsetHeight;
      totalPages = Math.ceil(scrollDim / delta);
      // Use page-count-based offset: go to last page
      offset = (totalPages - 1) * delta;
      // Sanity: clamp to maximum possible scroll
      var maxScroll = scrollDim - offsetDim;
      if (maxScroll < 0) maxScroll = 0;
      offset = Math.min(offset, maxScroll);
      if (offset < 0) offset = 0;
      console.log('[EPUB_BRIDGE] ' + caller + ' snapToLastPage vertical: ' +
        'scrollH=' + scrollDim + ' offsetH=' + offsetDim +
        ' delta=' + delta + ' totalPages=' + totalPages +
        ' offset=' + offset);
      container.scrollTo({ top: offset, left: 0, behavior: 'instant' });
    } else {
      // Horizontal axis
      scrollDim = container.scrollWidth;
      offsetDim = container.offsetWidth;
      totalPages = Math.ceil(scrollDim / delta);
      offset = (totalPages - 1) * delta;
      var maxScroll = scrollDim - offsetDim;
      if (maxScroll < 0) maxScroll = 0;
      offset = Math.min(offset, maxScroll);
      if (offset < 0) offset = 0;

      if (dir === 'rtl') {
        // RTL horizontal: scroll position is negative (or use default RTL scroll)
        console.log('[EPUB_BRIDGE] ' + caller + ' snapToLastPage horizontal RTL: ' +
          'scrollW=' + scrollDim + ' offsetW=' + offsetDim +
          ' delta=' + delta + ' totalPages=' + totalPages +
          ' offset=-' + offset);
        container.scrollTo({ top: 0, left: -offset, behavior: 'instant' });
      } else {
        console.log('[EPUB_BRIDGE] ' + caller + ' snapToLastPage horizontal LTR: ' +
          'scrollW=' + scrollDim + ' offsetW=' + offsetDim +
          ' delta=' + delta + ' totalPages=' + totalPages +
          ' offset=' + offset);
        container.scrollTo({ top: 0, left: offset, behavior: 'instant' });
      }
    }

    // Tell epub.js to re-check current position so it reports
    // the correct page/section after the scroll.
    // During a cross-section previous turn, the initial relocation shows
    // the section's first page; the actual target is the last page after this
    // snap. Animate only that final relocation to avoid a flash on page one.
    if (caller === 'previous' && !_scrollView) {
      _pageTurnAnimationPending = true;
    }
    rendition.reportLocation();
  }

  // Check if there are any images in the current view that haven't loaded yet.
  // If so, wait for them before snapping (their dimensions affect scroll size).
  var pendingImages = [];
  try {
    var iframes = container.querySelectorAll('iframe');
    for (var i = 0; i < iframes.length; i++) {
      var iDoc = iframes[i].contentDocument;
      if (!iDoc) continue;
      var imgs = iDoc.querySelectorAll('img, image, svg image');
      for (var j = 0; j < imgs.length; j++) {
        if (!imgs[j].complete) {
          pendingImages.push(imgs[j]);
        }
      }
    }
  } catch (e) {
    // Cross-origin or access errors — proceed without waiting
  }

  if (pendingImages.length > 0) {
    console.log('[EPUB_BRIDGE] ' + caller + ' snapToLastPage: waiting for ' +
      pendingImages.length + ' image(s) to load');
    var loaded = 0;
    var snapped = false;
    var timeout = null;
    function onImageReady() {
      loaded++;
      if (loaded >= pendingImages.length && !snapped) {
        snapped = true;
        if (timeout) clearTimeout(timeout);
        // Give one more frame for layout to settle after image load
        requestAnimationFrame(function () {
          setTimeout(doSnap, 0);
        });
      }
    }
    for (var k = 0; k < pendingImages.length; k++) {
      pendingImages[k].addEventListener('load', onImageReady);
      pendingImages[k].addEventListener('error', onImageReady);
    }
    // Safety timeout: don't wait forever (500ms max)
    timeout = setTimeout(function () {
      if (!snapped) {
        snapped = true;
        console.log('[EPUB_BRIDGE] ' + caller + ' snapToLastPage: image timeout, snapping anyway');
        doSnap();
      }
    }, 500);
  } else {
    // No pending images — snap immediately
    doSnap();
  }
}

/**
 * Snap to the nearest page boundary after navigating to a CFI or progress.
 * Without this, rendition.display(cfi) can leave the view between two pages,
 * causing a "cut in half" rendering artefact.
 */
function snapToNearestPage() {
  // Scroll view has no pages to snap to; display() already placed the target.
  if (_scrollView || !rendition || !rendition.manager) return;

  var manager = rendition.manager;
  var container = manager.container;
  var axis = manager.settings.axis;
  var dir = manager.settings.direction;

  // prev()/next() scroll by offsetHeight (vertical) or offsetWidth
  // (horizontal). rendition.display(cfi) places vertical pages by the page
  // height too (see moveTo() in epub.js), but horizontal ones by
  // layout.delta, so a horizontal offset is converted from delta-space to
  // offset-space to align with the boundaries page navigation uses.
  var step = (axis === 'vertical') ? container.offsetHeight : container.offsetWidth;
  var unit = (axis === 'vertical') ? step
      : (manager.layout ? manager.layout.delta : 0);

  if (!unit || unit <= 0 || !step || step <= 0) return;

  var currentScroll, pageIndex, snappedOffset, maxScroll;

  if (axis === 'vertical') {
    currentScroll = container.scrollTop;
    pageIndex = Math.round(currentScroll / unit);
    snappedOffset = pageIndex * step;
    maxScroll = container.scrollHeight - step;
    if (maxScroll < 0) maxScroll = 0;
    snappedOffset = Math.min(snappedOffset, maxScroll);
    if (snappedOffset < 0) snappedOffset = 0;
    container.scrollTo({ top: snappedOffset, left: 0, behavior: 'instant' });
  } else if (dir === 'rtl') {
    currentScroll = container.scrollLeft;
    pageIndex = Math.round(Math.abs(currentScroll) / unit);
    snappedOffset = -(pageIndex * step);
    maxScroll = container.scrollWidth - step;
    if (maxScroll < 0) maxScroll = 0;
    if (Math.abs(snappedOffset) > maxScroll) snappedOffset = -maxScroll;
    container.scrollTo({ top: 0, left: snappedOffset, behavior: 'instant' });
  } else {
    currentScroll = container.scrollLeft;
    pageIndex = Math.round(currentScroll / unit);
    snappedOffset = pageIndex * step;
    maxScroll = container.scrollWidth - step;
    if (maxScroll < 0) maxScroll = 0;
    snappedOffset = Math.min(snappedOffset, maxScroll);
    if (snappedOffset < 0) snappedOffset = 0;
    container.scrollTo({ top: 0, left: snappedOffset, behavior: 'instant' });
  }

  rendition.reportLocation();
}

// ── Helpers ───────────────────────────────────────────────────────────

function normalizedCoords(point, contents) {
  try {
    var iframe = contents.document.defaultView.frameElement;
    var iframeRect = iframe.getBoundingClientRect();
    // Normalize against the outer viewport (not the iframe), so coordinates
    // reflect the actual screen position. point.clientX/Y are relative to
    // the iframe viewport, so add the iframe's offset first.
    var outerW = window.innerWidth || iframeRect.width;
    var outerH = window.innerHeight || iframeRect.height;
    var x = (iframeRect.left + point.clientX) / outerW;
    var y = (iframeRect.top + point.clientY) / outerH;
    x = Math.max(0, Math.min(1, x));
    y = Math.max(0, Math.min(1, y));
    return { x: x, y: y };
  } catch (e) {
    return null;
  }
}

// ── Init signal ───────────────────────────────────────────────────────

window.flutter_inappwebview.callHandler('readyToLoad');
