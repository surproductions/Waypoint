'use strict';
/*
 * The website's code is written in public/app.jsx (React + JSX). Phones used to download a 2.8 MB
 * translator (Babel) and convert the whole file on every open, which took a second or more before anything
 * showed. Now the server converts it once when it starts and serves the result as /app.js (smaller, ready
 * to run). If converting ever fails, /app.js falls back to the old way so the site still opens.
 */
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const zlib = require('zlib');

const SRC = path.join(__dirname, '..', 'public', 'app.jsx');
const FALLBACK = `(function(){var s=document.createElement('script');s.src='https://cdnjs.cloudflare.com/ajax/libs/babel-standalone/7.23.5/babel.min.js';s.onload=function(){var a=document.createElement('script');a.type='text/babel';a.setAttribute('data-presets','react');a.src='/app.jsx';document.body.appendChild(a);window.Babel.transformScriptTags();};document.body.appendChild(s);})();`;

let built = null; // { code, gz, etag }
function build() {
  try {
    const babel = require('@babel/core');
    const out = babel.transformSync(fs.readFileSync(SRC, 'utf8'), {
      filename: 'app.jsx', babelrc: false, configFile: false, compact: true, comments: false,
      presets: [[require.resolve('@babel/preset-react'), { runtime: 'classic' }]],
    });
    const code = out.code;
    built = { code, gz: zlib.gzipSync(code), etag: '"' + crypto.createHash('sha1').update(code).digest('hex').slice(0, 16) + '"' };
  } catch (e) {
    console.error('Could not prepare app.js, phones will convert app.jsx themselves:', e.message);
    built = { code: FALLBACK, gz: zlib.gzipSync(FALLBACK), etag: '"fallback"' };
  }
  return built;
}

function serve(req, res) {
  const b = built || build();
  res.setHeader('Content-Type', 'application/javascript; charset=utf-8');
  res.setHeader('Cache-Control', 'no-cache');
  res.setHeader('ETag', b.etag);
  res.setHeader('Vary', 'Accept-Encoding');
  if (req.headers['if-none-match'] === b.etag) return res.status(304).end();
  if (/\bgzip\b/.test(req.headers['accept-encoding'] || '')) {
    res.setHeader('Content-Encoding', 'gzip');
    return res.end(b.gz);
  }
  res.end(b.code);
}

module.exports = { build, serve };
