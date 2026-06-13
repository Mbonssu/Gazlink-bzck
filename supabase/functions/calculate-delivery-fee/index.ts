// =====================================================
// GAZLINK — Edge Function : calculate-delivery-fee
// Calcule les frais de livraison selon :
//   - distance Haversine entre dépôt et client (GPS)
//   - priorité (normal / urgent / express)
//   - tarifs configurés par le dépôt
// =====================================================

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

// Formule Haversine — retourne la distance en km entre deux points GPS
function haversineKm(
  lat1: number, lng1: number,
  lat2: number, lng2: number
): number {
  const R = 6371; // rayon terrestre en km
  const dLat = ((lat2 - lat1) * Math.PI) / 180;
  const dLng = ((lng2 - lng1) * Math.PI) / 180;
  const a =
    Math.sin(dLat / 2) ** 2 +
    Math.cos((lat1 * Math.PI) / 180) *
    Math.cos((lat2 * Math.PI) / 180) *
    Math.sin(dLng / 2) ** 2;
  return R * 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
}

Deno.serve(async (req: Request) => {
  // Preflight CORS
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  try {
    // ── Auth ──────────────────────────────────────────
    const supabase = createClient(
      Deno.env.get("SUPABASE_URL")!,
      Deno.env.get("SUPABASE_ANON_KEY")!,
      { global: { headers: { Authorization: req.headers.get("Authorization")! } } }
    );

    const { data: { user }, error: authError } = await supabase.auth.getUser();
    if (authError || !user) {
      return new Response(JSON.stringify({ error: "Non autorisé" }), {
        status: 401, headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    // ── Body ──────────────────────────────────────────
    const { depot_id, adresse_id, priorite = "normal" } = await req.json();

    if (!depot_id || !adresse_id) {
      return new Response(
        JSON.stringify({ error: "depot_id et adresse_id sont requis" }),
        { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    if (!["normal", "urgent", "express"].includes(priorite)) {
      return new Response(
        JSON.stringify({ error: "priorite doit être normal | urgent | express" }),
        { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // ── Récupérer les coordonnées du dépôt ────────────
    const { data: depot, error: depotError } = await supabase
      .from("depots")
      .select("latitude, longitude, heure_ouverture, heure_fermeture, est_actif")
      .eq("id", depot_id)
      .single();

    if (depotError || !depot) {
      return new Response(JSON.stringify({ error: "Dépôt introuvable" }), {
        status: 404, headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    if (!depot.est_actif) {
      return new Response(JSON.stringify({ error: "Ce dépôt est inactif" }), {
        status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    // Vérifier les horaires
    const now = new Date();
    const heureActuelle = now.toTimeString().slice(0, 8); // HH:MM:SS
    if (heureActuelle < depot.heure_ouverture || heureActuelle > depot.heure_fermeture) {
      return new Response(
        JSON.stringify({
          error: "Dépôt fermé",
          heure_ouverture: depot.heure_ouverture,
          heure_fermeture: depot.heure_fermeture,
        }),
        { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    if (depot.latitude == null || depot.longitude == null) {
      return new Response(
        JSON.stringify({ error: "Coordonnées du dépôt non configurées" }),
        { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // ── Récupérer les coordonnées de l'adresse client ─
    const { data: adresse, error: adresseError } = await supabase
      .from("adresses_clients")
      .select("latitude, longitude, adresse")
      .eq("id", adresse_id)
      .eq("client_id", user.id)     // sécurité : l'adresse doit appartenir au client
      .eq("est_active", true)
      .single();

    if (adresseError || !adresse) {
      return new Response(JSON.stringify({ error: "Adresse introuvable" }), {
        status: 404, headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    if (adresse.latitude == null || adresse.longitude == null) {
      return new Response(
        JSON.stringify({ error: "Coordonnées de l'adresse non définies" }),
        { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // ── Calcul distance Haversine ─────────────────────
    const distanceKm = haversineKm(
      Number(depot.latitude),   Number(depot.longitude),
      Number(adresse.latitude), Number(adresse.longitude)
    );
    const distanceArrondie = Math.round(distanceKm * 10) / 10; // arrondi à 0.1 km

    // ── Récupérer les tarifs du dépôt ─────────────────
    const { data: tarif, error: tarifError } = await supabase
      .from("tarifs_livraison")
      .select("*")
      .eq("depot_id", depot_id)
      .single();

    // Tarifs par défaut si le dépôt n'a pas encore configuré les siens
    const fraisBase     = tarif?.frais_base      ?? 500;
    const coutParKm     = tarif?.cout_par_km     ?? 100;
    const distanceMax   = tarif?.distance_max_km ?? 20;
    const multiplicateur = priorite === "express"
      ? (tarif?.multiplicateur_express  ?? 2.00)
      : priorite === "urgent"
        ? (tarif?.multiplicateur_urgent ?? 1.50)
        : (tarif?.multiplicateur_normal ?? 1.00);

    // Vérifier la distance maximale de livraison
    if (distanceArrondie > distanceMax) {
      return new Response(
        JSON.stringify({
          error: "Adresse hors zone de livraison",
          distance_km: distanceArrondie,
          distance_max_km: distanceMax,
        }),
        { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // Calcul final
    const fraisBase_total = fraisBase + (distanceArrondie * coutParKm);
    const fraisLivraison  = Math.round(fraisBase_total * multiplicateur);

    // Durée estimée : 5 min de base + 3 min/km (approximatif Douala)
    const dureeEstimeeMinutes = Math.round(5 + distanceArrondie * 3);

    // ── Réponse ───────────────────────────────────────
    return new Response(
      JSON.stringify({
        success: true,
        distance_km:          distanceArrondie,
        frais_livraison:      fraisLivraison,
        duree_estimee_min:    dureeEstimeeMinutes,
        priorite,
        detail: {
          frais_base:         fraisBase,
          cout_par_km:        coutParKm,
          multiplicateur,
          calcul:             `(${fraisBase} + ${distanceArrondie} × ${coutParKm}) × ${multiplicateur} = ${fraisLivraison} FCFA`,
        },
      }),
      { status: 200, headers: { ...corsHeaders, "Content-Type": "application/json" } }
    );

  } catch (err) {
    console.error("calculate-delivery-fee error:", err);
    return new Response(JSON.stringify({ error: "Erreur serveur interne" }), {
      status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  }
});