export const origin = 'http://127.0.0.1:5173';

export function isAppUrl(value) {
  const url = URL.parse(value);
  return url?.protocol === 'http:' && url.origin === origin;
}
