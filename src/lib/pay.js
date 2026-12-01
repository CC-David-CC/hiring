export const currencies = ['USD', 'EUR', 'GBP', 'CAD', 'AUD', 'CHF', 'SEK', 'INR', 'JPY'];

function minorUnits(value, scale) {
  const text = String(value).trim();
  const match = /^\+?(\d*)(?:\.(\d*))?(?:e([+-]?\d+))?$/i.exec(text);
  if (!match || !(match[1] || match[2]) || text.length > 128) return null;
  const digits = (match[1] + (match[2] || '')).replace(/^0+/, '');
  if (!digits) return 0n;
  const shift = scale + Number(match[3] || 0) - (match[2]?.length || 0);
  if (digits.length + shift > 16 || digits.length + shift <= 0) return null;
  if (shift < 0 && !/^0+$/.test(digits.slice(shift))) return null;
  const units = BigInt(shift < 0 ? digits.slice(0, shift) : digits + '0'.repeat(shift));
  return units <= BigInt(Number.MAX_SAFE_INTEGER) ? units : null;
}

export function exactPay(value, currency) {
  if (!currencies.includes(currency)) return false;
  const scale = currency === 'JPY' ? 0 : 2;
  const original = minorUnits(value, scale);
  return original !== null && original === minorUnits(Number(value), scale);
}
