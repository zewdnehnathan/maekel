import { AppError } from '@maekel/shared';
import { z } from 'zod';

const base = process.env.RIDE_ROUTING_URL?.replace(/\/+$/, '');
const responseSchema = z.object({ code: z.literal('Ok'), routes: z.array(z.object({
  distance: z.number().positive(), duration: z.number().positive(),
  geometry: z.object({ coordinates: z.array(z.tuple([z.number(), z.number()])).min(2).max(5000) }),
})).min(1) });

export function validateRouting() {
  if (process.env.MAEKEL_ENV === 'production' && !base) throw new Error('Production Ride requires RIDE_ROUTING_URL');
  if (base) {
    const url = new URL(base);
    if (!['https:', 'http:'].includes(url.protocol) || url.username || url.password || url.search || url.hash) {
      throw new Error('Invalid RIDE_ROUTING_URL');
    }
  }
}

export async function roadRoute(pickupLat: number, pickupLng: number, dropoffLat: number, dropoffLng: number) {
  if (!base) return null;
  try {
    const url = `${base}/route/v1/driving/${pickupLng},${pickupLat};${dropoffLng},${dropoffLat}?overview=simplified&geometries=geojson`;
    const response = await fetch(url, { signal: AbortSignal.timeout(4500), redirect: 'error' });
    if (!response.ok) throw new Error('Routing request failed');
    const route = responseSchema.parse(await response.json()).routes[0];
    return { distanceKm: route.distance / 1000, etaMinutes: Math.max(1, Math.ceil(route.duration / 60)), points: route.geometry.coordinates };
  } catch {
    throw new AppError('Road routing is temporarily unavailable. Please retry.', 503, 'routing_unavailable');
  }
}
