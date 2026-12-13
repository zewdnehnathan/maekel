import { AppError } from './errors.js';

export function normalizePhone(raw: string): string {
  const digits = raw.replace(/\D/g, '');
  if (raw.startsWith('+') && digits.length >= 10) return `+${digits}`;
  if (digits.startsWith('251') && digits.length >= 12) return `+${digits}`;
  if (digits.length === 9) return `+251${digits}`;
  if (digits.length === 10 && digits.startsWith('0')) {
    return `+251${digits.slice(1)}`;
  }
  throw new AppError('Invalid Ethiopian phone', 400, 'invalid_phone');
}
