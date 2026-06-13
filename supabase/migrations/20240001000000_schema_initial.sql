-- =====================================================
-- GAZLINK — MIGRATION INITIALE
-- Version : 1.0.0
-- Description : Schéma complet corrigé et enrichi
-- Corrections :
--   - depot_id ajouté sur profils (gérant)
--   - table campagne_subvention (montant + durée configurables)
--   - table tarifs_livraison (distance + priorité par dépôt)
--   - triggers et fonctions mis à jour
-- =====================================================

-- =====================================================
-- SUPPRESSION (ordre FK)
-- =====================================================
DROP TABLE IF EXISTS public.historique_actions      CASCADE;
DROP TABLE IF EXISTS public.alertes_stock           CASCADE;
DROP TABLE IF EXISTS public.approvisionnements      CASCADE;
DROP TABLE IF EXISTS public.paiements               CASCADE;
DROP TABLE IF EXISTS public.livraisons              CASCADE;
DROP TABLE IF EXISTS public.commandes               CASCADE;
DROP TABLE IF EXISTS public.adresses_clients        CASCADE;
DROP TABLE IF EXISTS public.stock_bouteilles        CASCADE;
DROP TABLE IF EXISTS public.tarifs_livraison        CASCADE;
DROP TABLE IF EXISTS public.types_bouteilles        CASCADE;
DROP TABLE IF EXISTS public.livreurs                CASCADE;
DROP TABLE IF EXISTS public.depots                  CASCADE;
DROP TABLE IF EXISTS public.campagne_subvention     CASCADE;
DROP TABLE IF EXISTS public.profils                 CASCADE;

-- =====================================================
-- 1. CAMPAGNE_SUBVENTION
-- Gérée par l'admin global. Une seule ligne active à la fois.
-- =====================================================
CREATE TABLE public.campagne_subvention (
    id                  UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
    montant_subvention  INTEGER     NOT NULL DEFAULT 300,   -- FCFA par bouteille
    date_debut          DATE        NOT NULL,
    date_fin            DATE        NOT NULL,
    est_active          BOOLEAN     DEFAULT true,
    created_by          UUID,                               -- profil admin (FK ajoutée après)
    created_at          TIMESTAMPTZ DEFAULT now(),
    updated_at          TIMESTAMPTZ DEFAULT now(),
    CONSTRAINT dates_valides CHECK (date_fin > date_debut)
);

-- =====================================================
-- 2. PROFILS
-- Tous les utilisateurs. Soft delete via est_actif.
-- depot_id : renseigné uniquement pour les gérants de dépôt.
-- =====================================================
CREATE TABLE public.profils (
    id          UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
    email       TEXT        UNIQUE NOT NULL,
    nom         TEXT        NOT NULL,
    telephone   TEXT        UNIQUE NOT NULL,
    role        TEXT        NOT NULL CHECK (role IN ('client', 'livreur', 'admin_global', 'gerant_depot')),
    depot_id    UUID        NULL,                           -- FK vers depots (ajoutée après)
    est_actif   BOOLEAN     DEFAULT true,
    created_at  TIMESTAMPTZ DEFAULT now(),
    updated_at  TIMESTAMPTZ DEFAULT now(),
    deleted_at  TIMESTAMPTZ NULL
);

-- =====================================================
-- 3. DEPOTS
-- =====================================================
CREATE TABLE public.depots (
    id                  UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
    nom                 TEXT        NOT NULL,
    adresse             TEXT        NOT NULL,
    telephone           TEXT        NOT NULL,
    latitude            DECIMAL(10,8) NULL,
    longitude           DECIMAL(11,8) NULL,
    heure_ouverture     TIME        NOT NULL,
    heure_fermeture     TIME        NOT NULL,
    est_actif           BOOLEAN     DEFAULT true,
    created_at          TIMESTAMPTZ DEFAULT now(),
    updated_at          TIMESTAMPTZ DEFAULT now()
);

-- FK croisées profils <-> depots
ALTER TABLE public.profils
    ADD CONSTRAINT fk_profils_depot
    FOREIGN KEY (depot_id) REFERENCES public.depots(id) ON DELETE SET NULL;

ALTER TABLE public.campagne_subvention
    ADD CONSTRAINT fk_campagne_created_by
    FOREIGN KEY (created_by) REFERENCES public.profils(id) ON DELETE SET NULL;

-- =====================================================
-- 4. LIVREURS
-- Un livreur est un profil avec role='livreur', assigné à un dépôt.
-- =====================================================
CREATE TABLE public.livreurs (
    id                  UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
    profil_id           UUID        NOT NULL REFERENCES public.profils(id) ON DELETE RESTRICT,
    depot_id            UUID        NOT NULL REFERENCES public.depots(id) ON DELETE CASCADE,
    matricule_vehicule  TEXT,
    est_disponible      BOOLEAN     DEFAULT true,
    note_moyenne        DECIMAL(2,1) DEFAULT 0 CHECK (note_moyenne BETWEEN 0 AND 5),
    created_at          TIMESTAMPTZ DEFAULT now(),
    updated_at          TIMESTAMPTZ DEFAULT now(),
    UNIQUE(profil_id)   -- un profil = un seul livreur
);

-- =====================================================
-- 5. TYPES_BOUTEILLES
-- Chaque dépôt définit ses propres types et prix.
-- Le prix_subventionne est recalculé automatiquement
-- via trigger depuis la campagne active.
-- =====================================================
CREATE TABLE public.types_bouteilles (
    id                  UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
    depot_id            UUID        NOT NULL REFERENCES public.depots(id) ON DELETE CASCADE,
    nom                 TEXT        NOT NULL,               -- Ex: "Butane 12kg", "Propane 24kg"
    poids_kg            INTEGER     NOT NULL,
    prix_vente          INTEGER     NOT NULL,               -- Prix réel dépôt (ex: 6500)
    prix_subventionne   INTEGER     NOT NULL,               -- Prix payé par client (calculé auto)
    est_actif           BOOLEAN     DEFAULT true,
    created_at          TIMESTAMPTZ DEFAULT now(),
    updated_at          TIMESTAMPTZ DEFAULT now()
);

-- =====================================================
-- 6. TARIFS_LIVRAISON
-- Configurables par dépôt. Frais = base + (km * cout_km) * multiplicateur_priorite
-- =====================================================
CREATE TABLE public.tarifs_livraison (
    id                      UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
    depot_id                UUID        NOT NULL REFERENCES public.depots(id) ON DELETE CASCADE,
    frais_base              INTEGER     NOT NULL DEFAULT 500,   -- FCFA fixe quelle que soit la distance
    cout_par_km             INTEGER     NOT NULL DEFAULT 100,   -- FCFA par km
    -- Multiplicateurs selon la priorité (appliqués sur le total)
    multiplicateur_normal   DECIMAL(3,2) DEFAULT 1.00,
    multiplicateur_urgent   DECIMAL(3,2) DEFAULT 1.50,
    multiplicateur_express  DECIMAL(3,2) DEFAULT 2.00,
    distance_max_km         INTEGER     DEFAULT 20,             -- Rayon de livraison du dépôt
    created_at              TIMESTAMPTZ DEFAULT now(),
    updated_at              TIMESTAMPTZ DEFAULT now(),
    UNIQUE(depot_id)        -- un tarif par dépôt
);

-- =====================================================
-- 7. STOCK_BOUTEILLES
-- =====================================================
CREATE TABLE public.stock_bouteilles (
    id                  UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
    depot_id            UUID        NOT NULL REFERENCES public.depots(id) ON DELETE CASCADE,
    type_bouteille_id   UUID        NOT NULL REFERENCES public.types_bouteilles(id) ON DELETE CASCADE,
    quantite_pleine     INTEGER     DEFAULT 0 CHECK (quantite_pleine >= 0),
    quantite_vide       INTEGER     DEFAULT 0 CHECK (quantite_vide >= 0), -- bouteilles à échanger
    seuil_alerte        INTEGER     DEFAULT 5,
    last_updated        TIMESTAMPTZ DEFAULT now(),
    UNIQUE(depot_id, type_bouteille_id)
);

-- =====================================================
-- 8. ADRESSES_CLIENTS
-- =====================================================
CREATE TABLE public.adresses_clients (
    id              UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
    client_id       UUID        NOT NULL REFERENCES public.profils(id) ON DELETE CASCADE,
    libelle         TEXT        NOT NULL DEFAULT 'Domicile',  -- Ex: "Domicile", "Bureau"
    adresse         TEXT        NOT NULL,
    latitude        DECIMAL(10,8),
    longitude       DECIMAL(11,8),
    est_principale  BOOLEAN     DEFAULT false,
    est_active      BOOLEAN     DEFAULT true,
    created_at      TIMESTAMPTZ DEFAULT now()
);

-- =====================================================
-- 9. COMMANDES
-- =====================================================
CREATE TABLE public.commandes (
    id                      UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
    client_id               UUID        NOT NULL REFERENCES public.profils(id) ON DELETE RESTRICT,
    adresse_livraison_id    UUID        NOT NULL REFERENCES public.adresses_clients(id),
    type_bouteille_id       UUID        NOT NULL REFERENCES public.types_bouteilles(id),
    depot_id                UUID        NOT NULL REFERENCES public.depots(id),
    quantite                INTEGER     DEFAULT 1 CHECK (quantite > 0),

    -- Prix au moment de la commande (snapshot pour historique)
    prix_unitaire           INTEGER     NOT NULL,   -- prix_vente du dépôt
    prix_unitaire_client    INTEGER     NOT NULL,   -- prix_subventionne payé par client
    montant_total_depot     INTEGER     NOT NULL,   -- quantite * prix_unitaire (ce que reçoit le dépôt)
    montant_total_client    INTEGER     NOT NULL,   -- quantite * prix_unitaire_client
    subvention_appliquee    INTEGER     DEFAULT 0,  -- montant_total_depot - montant_total_client
    campagne_id             UUID        REFERENCES public.campagne_subvention(id),  -- campagne utilisée

    -- Livraison
    distance_km             DECIMAL(6,2),           -- calculée au moment de la commande
    frais_livraison         INTEGER     NOT NULL DEFAULT 0,
    montant_a_payer_client  INTEGER     NOT NULL,   -- montant_total_client + frais_livraison

    -- Statut
    statut      TEXT    DEFAULT 'en_attente' CHECK (statut IN (
                    'en_attente', 'confirmee', 'preparee',
                    'en_livraison', 'livree', 'annulee'
                )),
    priorite    TEXT    DEFAULT 'normal' CHECK (priorite IN ('normal', 'urgent', 'express')),
    est_echange BOOLEAN DEFAULT false,  -- client échange une bouteille vide contre pleine
    note_client INTEGER CHECK (note_client BETWEEN 1 AND 5),  -- note après livraison
    commentaire TEXT,

    created_at  TIMESTAMPTZ DEFAULT now(),
    updated_at  TIMESTAMPTZ DEFAULT now(),
    livree_le   TIMESTAMPTZ NULL
);

-- =====================================================
-- 10. LIVRAISONS
-- Suivi GPS temps réel. Un livreur peut avoir plusieurs
-- livraisons actives simultanément.
-- =====================================================
CREATE TABLE public.livraisons (
    id                  UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
    commande_id         UUID        NOT NULL REFERENCES public.commandes(id) ON DELETE CASCADE,
    livreur_id          UUID        NOT NULL REFERENCES public.livreurs(id),
    statut_livraison    TEXT        DEFAULT 'assigne' CHECK (statut_livraison IN (
                            'assigne', 'pris_en_charge', 'en_route',
                            'arrive_site', 'livree', 'retour_entrepot'
                        )),
    -- GPS temps réel (mis à jour en continu via Supabase Realtime)
    position_latitude   DECIMAL(10,8),
    position_longitude  DECIMAL(11,8),
    position_updated_at TIMESTAMPTZ,               -- timestamp du dernier ping GPS

    distance_parcourue  DECIMAL(10,2),             -- km parcourus
    duree_estimee       INTEGER,                   -- minutes estimées restantes
    heure_depart        TIMESTAMPTZ,
    heure_arrivee       TIMESTAMPTZ,
    created_at          TIMESTAMPTZ DEFAULT now(),
    UNIQUE(commande_id)                            -- une livraison par commande
);

-- =====================================================
-- 11. PAIEMENTS
-- Paiement à la livraison (Orange Money / MTN Money).
-- =====================================================
CREATE TABLE public.paiements (
    id                      UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
    commande_id             UUID        NOT NULL REFERENCES public.commandes(id) ON DELETE RESTRICT,
    client_id               UUID        NOT NULL REFERENCES public.profils(id),
    moyen_paiement          TEXT        NOT NULL CHECK (moyen_paiement IN ('orange_money', 'mtn_money', 'especes')),
    telephone_transaction   TEXT        NOT NULL,
    reference_transaction   TEXT        UNIQUE,    -- réf Orange/MTN
    montant                 INTEGER     NOT NULL,
    statut                  TEXT        DEFAULT 'en_attente' CHECK (statut IN (
                                'en_attente', 'confirme', 'echoue', 'rembourse'
                            )),
    paid_at                 TIMESTAMPTZ,
    created_at              TIMESTAMPTZ DEFAULT now()
);

-- =====================================================
-- 12. ALERTES_STOCK
-- =====================================================
CREATE TABLE public.alertes_stock (
    id                  UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
    depot_id            UUID        NOT NULL REFERENCES public.depots(id),
    type_bouteille_id   UUID        NOT NULL REFERENCES public.types_bouteilles(id),
    niveau_actuel       INTEGER,
    seuil_alerte        INTEGER,
    est_resolue         BOOLEAN     DEFAULT false,
    created_at          TIMESTAMPTZ DEFAULT now(),
    resolue_le          TIMESTAMPTZ,
    UNIQUE(depot_id, type_bouteille_id, est_resolue)  -- pas de doublon d'alerte active
);

-- =====================================================
-- 13. APPROVISIONNEMENTS
-- =====================================================
CREATE TABLE public.approvisionnements (
    id                  UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
    depot_id            UUID        NOT NULL REFERENCES public.depots(id),
    type_bouteille_id   UUID        NOT NULL REFERENCES public.types_bouteilles(id),
    quantite_pleine     INTEGER     NOT NULL CHECK (quantite_pleine > 0),
    cout_achat_unitaire INTEGER     NOT NULL,
    montant_total       INTEGER     NOT NULL,
    fournisseur         TEXT,
    created_at          TIMESTAMPTZ DEFAULT now()
);

-- =====================================================
-- 14. HISTORIQUE_ACTIONS (logs)
-- =====================================================
CREATE TABLE public.historique_actions (
    id              BIGSERIAL   PRIMARY KEY,
    utilisateur_id  UUID        REFERENCES public.profils(id) ON DELETE SET NULL,
    action          TEXT        NOT NULL,
    -- Actions possibles : commande_passee, commande_annulee, livraison_assignee,
    -- livraison_terminee, stock_modifie, approvisionnement, paiement_confirme,
    -- compte_desactive, role_change, subvention_modifiee, alerte_stock
    details         JSONB,
    ip_address      INET,
    created_at      TIMESTAMPTZ DEFAULT now()
);

-- =====================================================
-- INDEX
-- =====================================================
CREATE INDEX idx_profils_role         ON public.profils(role);
CREATE INDEX idx_profils_depot        ON public.profils(depot_id);
CREATE INDEX idx_profils_actif        ON public.profils(est_actif);

CREATE INDEX idx_commandes_client     ON public.commandes(client_id);
CREATE INDEX idx_commandes_depot      ON public.commandes(depot_id);
CREATE INDEX idx_commandes_statut     ON public.commandes(statut);
CREATE INDEX idx_commandes_priorite   ON public.commandes(priorite);
CREATE INDEX idx_commandes_created    ON public.commandes(created_at DESC);

CREATE INDEX idx_livraisons_livreur   ON public.livraisons(livreur_id);
CREATE INDEX idx_livraisons_statut    ON public.livraisons(statut_livraison);

CREATE INDEX idx_stock_depot_type     ON public.stock_bouteilles(depot_id, type_bouteille_id);

CREATE INDEX idx_historique_user      ON public.historique_actions(utilisateur_id, created_at DESC);
CREATE INDEX idx_historique_action    ON public.historique_actions(action, created_at DESC);

CREATE INDEX idx_alertes_depot        ON public.alertes_stock(depot_id, est_resolue);

CREATE INDEX idx_paiements_commande   ON public.paiements(commande_id);
CREATE INDEX idx_paiements_statut     ON public.paiements(statut);

-- =====================================================
-- FONCTIONS UTILITAIRES
-- =====================================================

-- Retourne la campagne de subvention active (ou NULL)
CREATE OR REPLACE FUNCTION get_campagne_active()
RETURNS public.campagne_subvention AS $$
    SELECT * FROM public.campagne_subvention
    WHERE est_active = true
      AND date_debut <= CURRENT_DATE
      AND date_fin   >= CURRENT_DATE
    ORDER BY created_at DESC
    LIMIT 1;
$$ LANGUAGE sql SECURITY DEFINER STABLE;

-- Vérifie si un dépôt est ouvert maintenant
CREATE OR REPLACE FUNCTION depot_est_ouvert(p_depot_id UUID)
RETURNS BOOLEAN AS $$
DECLARE
    v_ouv  TIME;
    v_ferm TIME;
    v_actif BOOLEAN;
BEGIN
    SELECT heure_ouverture, heure_fermeture, est_actif
    INTO v_ouv, v_ferm, v_actif
    FROM public.depots WHERE id = p_depot_id;

    RETURN v_actif AND (CURRENT_TIME BETWEEN v_ouv AND v_ferm);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER STABLE;

-- Calcule les frais de livraison selon distance + priorité
CREATE OR REPLACE FUNCTION calculer_frais_livraison(
    p_depot_id  UUID,
    p_distance  DECIMAL,
    p_priorite  TEXT
)
RETURNS INTEGER AS $$
DECLARE
    v_base      INTEGER;
    v_cout_km   INTEGER;
    v_multi     DECIMAL(3,2);
    v_frais     INTEGER;
BEGIN
    SELECT
        frais_base,
        cout_par_km,
        CASE p_priorite
            WHEN 'urgent'  THEN multiplicateur_urgent
            WHEN 'express' THEN multiplicateur_express
            ELSE multiplicateur_normal
        END
    INTO v_base, v_cout_km, v_multi
    FROM public.tarifs_livraison
    WHERE depot_id = p_depot_id;

    IF NOT FOUND THEN
        -- Tarif par défaut si le dépôt n'a pas encore configuré
        RETURN 500;
    END IF;

    v_frais := ROUND((v_base + (p_distance * v_cout_km)) * v_multi);
    RETURN v_frais;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER STABLE;

-- =====================================================
-- TRIGGER : prix subventionné auto sur types_bouteilles
-- Recalcule prix_subventionne à chaque INSERT/UPDATE
-- =====================================================
CREATE OR REPLACE FUNCTION sync_prix_subventionne()
RETURNS TRIGGER AS $$
DECLARE
    v_campagne public.campagne_subvention;
BEGIN
    v_campagne := get_campagne_active();
    IF v_campagne IS NOT NULL THEN
        NEW.prix_subventionne := GREATEST(0, NEW.prix_vente - v_campagne.montant_subvention);
    ELSE
        NEW.prix_subventionne := NEW.prix_vente; -- pas de campagne = pas de réduction
    END IF;
    NEW.updated_at := now();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE TRIGGER trg_sync_prix_subventionne
BEFORE INSERT OR UPDATE OF prix_vente ON public.types_bouteilles
FOR EACH ROW EXECUTE FUNCTION sync_prix_subventionne();

-- =====================================================
-- TRIGGER : snapshot prix + calcul montants à la commande
-- =====================================================
CREATE OR REPLACE FUNCTION snapshot_commande()
RETURNS TRIGGER AS $$
DECLARE
    v_type      public.types_bouteilles;
    v_campagne  public.campagne_subvention;
BEGIN
    -- Récupérer le type de bouteille
    SELECT * INTO v_type FROM public.types_bouteilles WHERE id = NEW.type_bouteille_id;

    -- Campagne active
    v_campagne := get_campagne_active();

    -- Snapshot des prix
    NEW.prix_unitaire       := v_type.prix_vente;
    NEW.prix_unitaire_client := v_type.prix_subventionne;
    NEW.campagne_id         := v_campagne.id;

    -- Montants
    NEW.montant_total_depot  := NEW.quantite * NEW.prix_unitaire;
    NEW.montant_total_client := NEW.quantite * NEW.prix_unitaire_client;
    NEW.subvention_appliquee := NEW.montant_total_depot - NEW.montant_total_client;

    -- Frais de livraison (distance déjà renseignée par l'app Flutter)
    NEW.frais_livraison := calculer_frais_livraison(
        NEW.depot_id,
        COALESCE(NEW.distance_km, 0),
        NEW.priorite
    );

    -- Montant final client
    NEW.montant_a_payer_client := NEW.montant_total_client + NEW.frais_livraison;

    NEW.updated_at := now();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE TRIGGER trg_snapshot_commande
BEFORE INSERT ON public.commandes
FOR EACH ROW EXECUTE FUNCTION snapshot_commande();

-- =====================================================
-- TRIGGER : mise à jour stock après commande confirmée
-- =====================================================
CREATE OR REPLACE FUNCTION maj_stock_apres_commande()
RETURNS TRIGGER AS $$
BEGIN
    -- Décrémenter le stock plein
    UPDATE public.stock_bouteilles
    SET quantite_pleine = quantite_pleine - NEW.quantite,
        last_updated    = now()
    WHERE depot_id          = NEW.depot_id
      AND type_bouteille_id = NEW.type_bouteille_id;

    -- Si échange : incrémenter les vides
    IF NEW.est_echange THEN
        UPDATE public.stock_bouteilles
        SET quantite_vide = quantite_vide + NEW.quantite,
            last_updated  = now()
        WHERE depot_id          = NEW.depot_id
          AND type_bouteille_id = NEW.type_bouteille_id;
    END IF;

    -- Créer alerte si stock bas (évite les doublons d'alertes actives)
    INSERT INTO public.alertes_stock (depot_id, type_bouteille_id, niveau_actuel, seuil_alerte)
    SELECT depot_id, type_bouteille_id, quantite_pleine, seuil_alerte
    FROM public.stock_bouteilles
    WHERE depot_id          = NEW.depot_id
      AND type_bouteille_id = NEW.type_bouteille_id
      AND quantite_pleine  <= seuil_alerte
    ON CONFLICT (depot_id, type_bouteille_id, est_resolue) DO NOTHING;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE TRIGGER trg_maj_stock
AFTER INSERT ON public.commandes
FOR EACH ROW
WHEN (NEW.statut = 'confirmee')
EXECUTE FUNCTION maj_stock_apres_commande();

-- =====================================================
-- TRIGGER : updated_at automatique
-- =====================================================
CREATE OR REPLACE FUNCTION set_updated_at()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at := now();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_updated_at_profils
    BEFORE UPDATE ON public.profils
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TRIGGER trg_updated_at_depots
    BEFORE UPDATE ON public.depots
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TRIGGER trg_updated_at_livreurs
    BEFORE UPDATE ON public.livreurs
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TRIGGER trg_updated_at_types_bouteilles
    BEFORE UPDATE ON public.types_bouteilles
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TRIGGER trg_updated_at_commandes
    BEFORE UPDATE ON public.commandes
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TRIGGER trg_updated_at_tarifs
    BEFORE UPDATE ON public.tarifs_livraison
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();