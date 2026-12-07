    window.getLogoFallbackSvg = function(variant) {
      var isFull = variant === 'full';
      var viewBox = isFull ? '0 0 520 430' : '45 10 430 275';

      var emblemDefs =
        '<defs>' +
          '<linearGradient id="bsSwoosh" x1="0%" y1="0%" x2="100%" y2="100%">' +
            '<stop offset="0%" stop-color="#38BDF8"/>' +
            '<stop offset="55%" stop-color="#0EA5E9"/>' +
            '<stop offset="100%" stop-color="#1D4ED8"/>' +
          '</linearGradient>' +
          '<linearGradient id="bsChrome" x1="0%" y1="0%" x2="100%" y2="0%">' +
            '<stop offset="0%" stop-color="#334155"/>' +
            '<stop offset="22%" stop-color="#F8FAFC"/>' +
            '<stop offset="48%" stop-color="#94A3B8"/>' +
            '<stop offset="75%" stop-color="#FFFFFF"/>' +
            '<stop offset="100%" stop-color="#1E293B"/>' +
          '</linearGradient>' +
          '<linearGradient id="bsSilverBezel" x1="0%" y1="0%" x2="100%" y2="100%">' +
            '<stop offset="0%" stop-color="#FFFFFF"/>' +
            '<stop offset="45%" stop-color="#CBD5E1"/>' +
            '<stop offset="100%" stop-color="#64748B"/>' +
          '</linearGradient>' +
          '<linearGradient id="bsScreen" x1="0%" y1="0%" x2="100%" y2="100%">' +
            '<stop offset="0%" stop-color="#1E293B"/>' +
            '<stop offset="100%" stop-color="#090D16"/>' +
          '</linearGradient>' +
          '<linearGradient id="bsNavyWord" x1="0%" y1="0%" x2="0%" y2="100%">' +
            '<stop offset="0%" stop-color="#1E3A8A"/>' +
            '<stop offset="45%" stop-color="#0F172A"/>' +
            '<stop offset="100%" stop-color="#020617"/>' +
          '</linearGradient>' +
          '<linearGradient id="bsCyanWord" x1="0%" y1="0%" x2="0%" y2="100%">' +
            '<stop offset="0%" stop-color="#38BDF8"/>' +
            '<stop offset="55%" stop-color="#0284C7"/>' +
            '<stop offset="100%" stop-color="#1D4ED8"/>' +
          '</linearGradient>' +
          '<linearGradient id="bsProBadge" x1="0%" y1="0%" x2="100%" y2="100%">' +
            '<stop offset="0%" stop-color="#FFFFFF"/>' +
            '<stop offset="60%" stop-color="#E2E8F0"/>' +
            '<stop offset="100%" stop-color="#94A3B8"/>' +
          '</linearGradient>' +
          '<clipPath id="poleGlassClip">' +
            '<rect x="-27" y="-66" width="54" height="132" rx="4"/>' +
          '</clipPath>' +
          '<filter id="softGlow" x="-10%" y="-10%" width="120%" height="120%">' +
            '<feDropShadow dx="0" dy="2" stdDeviation="3" flood-color="#FFFFFF" flood-opacity="0.35"/>' +
          '</filter>' +
        '</defs>';

      var emblemArt =
        '<!-- Blue Orbital Swoosh -->' +
        '<path d="M 248 64 C 345 25, 435 42, 422 105 L 392 105 C 398 62, 332 52, 255 74 Z" fill="url(#bsSwoosh)"/>' +
        '<path d="M 150 96 C 68 145, 58 242, 165 256 C 202 260, 232 252, 255 242 C 224 258, 185 268, 145 262 C 36 246, 46 136, 146 86 Z" fill="url(#bsSwoosh)"/>' +

        '<!-- Tilted Barber Pole -->' +
        '<g transform="translate(182, 140) rotate(17)">' +
          '<!-- Top & Bottom Chrome Caps -->' +
          '<path d="M -27 -76 A 27 25 0 0 1 27 -76 Z" fill="url(#bsChrome)" stroke="#0F172A" stroke-width="2.5"/>' +
          '<path d="M -27 76 A 27 25 0 0 0 27 76 Z" fill="url(#bsChrome)" stroke="#0F172A" stroke-width="2.5"/>' +
          '<!-- Glass Cylinder & Diagonal Stripes -->' +
          '<g clip-path="url(#poleGlassClip)">' +
            '<rect x="-27" y="-66" width="54" height="132" fill="#FFFFFF"/>' +
            '<g transform="rotate(-28)">' +
              '<rect x="-60" y="-95" width="140" height="22" fill="#DC2626"/>' +
              '<rect x="-60" y="-51" width="140" height="22" fill="#1D4ED8"/>' +
              '<rect x="-60" y="-7" width="140" height="22" fill="#DC2626"/>' +
              '<rect x="-60" y="37" width="140" height="22" fill="#1D4ED8"/>' +
              '<rect x="-60" y="81" width="140" height="22" fill="#DC2626"/>' +
            '</g>' +
            '<!-- Cylinder Shading & Glass Specular -->' +
            '<rect x="-27" y="-66" width="12" height="132" fill="#FFFFFF" fill-opacity="0.35"/>' +
            '<rect x="13" y="-66" width="14" height="132" fill="#0F172A" fill-opacity="0.28"/>' +
          '</g>' +
          '<rect x="-27" y="-66" width="54" height="132" fill="none" stroke="#0F172A" stroke-width="2.5"/>' +
          '<!-- Chrome Collar Rings -->' +
          '<rect x="-33" y="-78" width="66" height="14" rx="5" fill="url(#bsChrome)" stroke="#0F172A" stroke-width="2.5"/>' +
          '<rect x="-33" y="64" width="66" height="14" rx="5" fill="url(#bsChrome)" stroke="#0F172A" stroke-width="2.5"/>' +
        '</g>' +

        '<!-- POS Terminal Stand & Monitor -->' +
        '<g transform="translate(222, 82)">' +
          '<!-- Stand Neck & Base -->' +
          '<path d="M 82 126 L 146 126 L 160 156 L 74 156 Z" fill="#1E293B" stroke="#0F172A" stroke-width="2"/>' +
          '<path d="M 38 153 L 182 153 C 190 153, 194 166, 184 168 L 36 168 C 28 168, 30 153, 38 153 Z" fill="url(#bsSilverBezel)" stroke="#0F172A" stroke-width="2"/>' +
          '<!-- Outer Silver Bezel -->' +
          '<polygon points="34,14 214,0 226,12 198,132 14,124" fill="url(#bsSilverBezel)" stroke="#0F172A" stroke-width="2.5" stroke-linejoin="round"/>' +
          '<!-- Inner Glossy Black Screen -->' +
          '<polygon points="41,22 204,10 185,121 23,114" fill="url(#bsScreen)"/>' +
          '<!-- Screen Content: Barber Scissors -->' +
          '<g transform="translate(68, 68) rotate(-8)">' +
            '<line x1="-14" y1="-22" x2="12" y2="14" stroke="#F8FAFC" stroke-width="4.5" stroke-linecap="round"/>' +
            '<line x1="14" y1="-22" x2="-12" y2="14" stroke="#F8FAFC" stroke-width="4.5" stroke-linecap="round"/>' +
            '<circle cx="0" cy="-4" r="2.2" fill="#0F172A"/>' +
            '<circle cx="-14" cy="18" r="6.5" fill="none" stroke="#F8FAFC" stroke-width="3.5"/>' +
            '<circle cx="14" cy="18" r="6.5" fill="none" stroke="#F8FAFC" stroke-width="3.5"/>' +
          '</g>' +
          '<!-- Screen Content: 6 Product/Service Grid Tiles -->' +
          '<g transform="matrix(1, -0.06, -0.16, 1, 108, 28)">' +
            '<rect x="0" y="0" width="22" height="15" rx="3" fill="#E2E8F0"/>' +
            '<rect x="27" y="0" width="22" height="15" rx="3" fill="#E2E8F0"/>' +
            '<rect x="54" y="0" width="22" height="15" rx="3" fill="#E2E8F0"/>' +
            '<rect x="0" y="20" width="22" height="15" rx="3" fill="#E2E8F0"/>' +
            '<rect x="27" y="20" width="22" height="15" rx="3" fill="#E2E8F0"/>' +
            '<rect x="54" y="20" width="22" height="15" rx="3" fill="#E2E8F0"/>' +
            '<!-- Blue Checkout Button with Cart -->' +
            '<rect x="0" y="42" width="76" height="28" rx="5" fill="url(#bsSwoosh)"/>' +
            '<path d="M 26 49 L 30 49 L 33 60 L 45 60 L 48 52 L 32 52" fill="none" stroke="#FFFFFF" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"/>' +
            '<circle cx="34" cy="64" r="2" fill="#FFFFFF"/>' +
            '<circle cx="44" cy="64" r="2" fill="#FFFFFF"/>' +
          '</g>' +
        '</g>';

      var wordmarkArt = isFull ? (
        '<g filter="url(#softGlow)">' +
          '<!-- BarberSync Wordmark -->' +
          '<text x="260" y="324" text-anchor="middle" font-family="Plus Jakarta Sans, Arial Black, sans-serif" font-weight="800" font-style="italic" font-size="66" letter-spacing="-1.5">' +
            '<tspan fill="url(#bsNavyWord)">Barber</tspan><tspan fill="url(#bsCyanWord)">Sync</tspan>' +
          '</text>' +
          '<!-- Curved Blue Swoosh Underline -->' +
          '<path d="M 32 355 C 125 326, 245 324, 345 335 C 245 332, 130 338, 32 355 Z" fill="url(#bsSwoosh)"/>' +
          '<!-- Three Speed Lines -->' +
          '<polygon points="292,343 374,343 371,348 288,348" fill="url(#bsSwoosh)"/>' +
          '<polygon points="298,352 371,352 368,357 294,357" fill="url(#bsSwoosh)"/>' +
          '<polygon points="304,361 368,361 365,366 300,366" fill="url(#bsSwoosh)"/>' +
          '<!-- Metallic Pro Badge -->' +
          '<g transform="translate(382, 333) skewX(-11)">' +
            '<rect x="0" y="0" width="106" height="42" rx="10" fill="url(#bsProBadge)" stroke="#334155" stroke-width="1.8"/>' +
            '<text x="53" y="31" text-anchor="middle" font-family="Plus Jakarta Sans, Arial Black, sans-serif" font-weight="800" font-size="31" fill="#0B1736">Pro</text>' +
          '</g>' +
          '<!-- Tagline -->' +
          '<text x="260" y="405" text-anchor="middle" font-family="Plus Jakarta Sans, Arial, sans-serif" font-weight="800" font-size="16" letter-spacing="4.8" fill="#0F172A">SMART POS FOR BARBERSHOP</text>' +
        '</g>'
      ) : '';

      var fullSvg = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="' + viewBox + '">' + emblemDefs + emblemArt + wordmarkArt + '</svg>';
      return 'data:image/svg+xml;charset=UTF-8,' + encodeURIComponent(fullSvg);
    };

    window.getActiveLogoSrc = function(variant) {
      var customUrl = (window.APP_STATE && APP_STATE.data && APP_STATE.data.settings && APP_STATE.data.settings.logo_url)
        ? String(APP_STATE.data.settings.logo_url).trim()
        : '';
      return customUrl || window.getLogoFallbackSvg(variant || 'icon');
    };

    window.handleLogoError = function(imgEl, variant) {
      if (!imgEl) return;
      imgEl.onerror = null;
      imgEl.src = window.getLogoFallbackSvg(variant || 'icon');
    };

    window.applyBrandLogos = function() {
      var imgs = document.querySelectorAll('.app-logo-sync');
      for (var i = 0; i < imgs.length; i++) {
        var el = imgs[i];
        var variant = el.getAttribute('data-logo-variant') || 'icon';
        var src = window.getActiveLogoSrc(variant);
        el.onerror = (function(target, v) {
          return function() { window.handleLogoError(target, v); };
        })(el, variant);
        el.src = src;
      }
    };
