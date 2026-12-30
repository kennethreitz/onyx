// Keep actionable controls legible and consistent across the native and reader palettes.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const theme = readFileSync(new URL('../../Sources/Onyx/Theme.swift', import.meta.url), 'utf8');
const css = readFileSync(new URL('../../Resources/web/reader.css', import.meta.url), 'utf8');

function nativeColors(name) {
  const match = theme.match(new RegExp(`static let ${name} = dyn\\(0x([\\da-f]{6}), 0x([\\da-f]{6})\\)`, 'i'));
  assert.ok(match, `Missing native palette color ${name}`);
  return match.slice(1).map(hex => hex.toLowerCase());
}

function luminance(hex) {
  const rgb = hex.match(/../g).map(pair => parseInt(pair, 16) / 255)
    .map(v => v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4);
  return rgb[0] * 0.2126 + rgb[1] * 0.7152 + rgb[2] * 0.0722;
}

function contrast(a, b) {
  const x = luminance(a), y = luminance(b);
  return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05);
}

for (const [index, appearance] of ['light', 'dark'].entries()) {
  test(`${appearance} controls contrast with the paper surfaces`, () => {
    const control = nativeColors('control')[index];
    const block = css.match(new RegExp(`\\.theme-${appearance}\\s*\\{([^}]+)\\}`))?.[1];
    assert.ok(block, `Missing ${appearance} reader palette`);
    const readerControl = block.match(/--text-control:\s*#([\da-f]{6})/i)?.[1];
    assert.equal(readerControl?.toLowerCase(), control, 'Reader and native controls should match');
    for (const surface of ['paper', 'paperAlt', 'secondary', 'secondaryAlt']) {
      const ratio = contrast(control, nativeColors(surface)[index]);
      assert.ok(ratio >= 4.5, `${surface} contrast is ${ratio.toFixed(2)}:1`);
    }
  });
}
