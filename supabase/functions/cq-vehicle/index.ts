import { createVehicleHandler, createWifiGeolocator } from './vehicle.mjs';

Deno.serve(createVehicleHandler({
  url: Deno.env.get('SUPABASE_URL'),
  serviceKey: Deno.env.get('SUPABASE_SERVICE_ROLE_KEY'),
  // Opt in only with an HTTPS Ichnaea provider that permits use with OpenStreetMap and retaining history.
  geolocate: createWifiGeolocator(Deno.env.get('CQV_WIFI_GEO_URL'), Deno.env.get('CQV_WIFI_GEO_TOKEN')),
}));
