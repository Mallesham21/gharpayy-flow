


SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;


COMMENT ON SCHEMA "public" IS 'standard public schema';



CREATE EXTENSION IF NOT EXISTS "pg_graphql" WITH SCHEMA "graphql";






CREATE EXTENSION IF NOT EXISTS "pg_stat_statements" WITH SCHEMA "extensions";






CREATE EXTENSION IF NOT EXISTS "pgcrypto" WITH SCHEMA "extensions";






CREATE EXTENSION IF NOT EXISTS "supabase_vault" WITH SCHEMA "vault";






CREATE EXTENSION IF NOT EXISTS "uuid-ossp" WITH SCHEMA "extensions";






CREATE TYPE "public"."app_role" AS ENUM (
    'admin',
    'manager',
    'agent',
    'owner'
);


ALTER TYPE "public"."app_role" OWNER TO "postgres";


CREATE TYPE "public"."bed_status" AS ENUM (
    'vacant',
    'occupied',
    'vacating_soon',
    'blocked',
    'reserved',
    'booked'
);


ALTER TYPE "public"."bed_status" OWNER TO "postgres";


CREATE TYPE "public"."booking_status" AS ENUM (
    'pending',
    'confirmed',
    'cancelled',
    'checked_in',
    'checked_out'
);


ALTER TYPE "public"."booking_status" OWNER TO "postgres";


CREATE TYPE "public"."lead_source" AS ENUM (
    'whatsapp',
    'website',
    'instagram',
    'facebook',
    'phone',
    'landing_page'
);


ALTER TYPE "public"."lead_source" OWNER TO "postgres";


CREATE TYPE "public"."lock_type" AS ENUM (
    'visit_scheduled',
    'pre_booking',
    'virtual_tour',
    'reservation_hold'
);


ALTER TYPE "public"."lock_type" OWNER TO "postgres";


CREATE TYPE "public"."payment_status" AS ENUM (
    'unpaid',
    'partial',
    'paid'
);


ALTER TYPE "public"."payment_status" OWNER TO "postgres";


CREATE TYPE "public"."pipeline_stage" AS ENUM (
    'new',
    'contacted',
    'requirement_collected',
    'property_suggested',
    'visit_scheduled',
    'visit_completed',
    'booked',
    'lost'
);


ALTER TYPE "public"."pipeline_stage" OWNER TO "postgres";


CREATE TYPE "public"."room_status" AS ENUM (
    'occupied',
    'vacating',
    'vacant',
    'blocked'
);


ALTER TYPE "public"."room_status" OWNER TO "postgres";


CREATE TYPE "public"."visit_outcome" AS ENUM (
    'booked',
    'considering',
    'not_interested'
);


ALTER TYPE "public"."visit_outcome" OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."auto_create_beds"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
DECLARE
  i integer;
BEGIN
  FOR i IN 1..NEW.bed_count LOOP
    INSERT INTO beds (room_id, bed_number) VALUES (NEW.id, 'B' || i);
  END LOOP;
  RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."auto_create_beds"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."auto_lock_stale_rooms"() RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
BEGIN
  UPDATE rooms
  SET auto_locked = true
  WHERE last_confirmed_at < now() - interval '24 hours'
    AND auto_locked = false
    AND status != 'occupied';
END;
$$;


ALTER FUNCTION "public"."auto_lock_stale_rooms"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."auto_score_lead"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
BEGIN
  PERFORM calculate_lead_score(NEW.id);
  RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."auto_score_lead"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."calculate_lead_score"("p_lead_id" "uuid") RETURNS integer
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
DECLARE
  v_score integer := 0;
  v_lead leads%ROWTYPE;
  v_visit_count integer;
  v_conv_count integer;
BEGIN
  SELECT * INTO v_lead FROM leads WHERE id = p_lead_id;
  IF NOT FOUND THEN RETURN 0; END IF;

  CASE v_lead.status
    WHEN 'new' THEN v_score := 10;
    WHEN 'contacted' THEN v_score := 20;
    WHEN 'requirement_collected' THEN v_score := 35;
    WHEN 'property_suggested' THEN v_score := 50;
    WHEN 'visit_scheduled' THEN v_score := 65;
    WHEN 'visit_completed' THEN v_score := 80;
    WHEN 'booked' THEN v_score := 100;
    WHEN 'lost' THEN v_score := 5;
    ELSE v_score := 10;
  END CASE;

  IF v_lead.first_response_time_min IS NOT NULL AND v_lead.first_response_time_min <= 5 THEN
    v_score := v_score + 10;
  END IF;

  IF v_lead.budget IS NOT NULL AND v_lead.budget != '' THEN
    v_score := v_score + 5;
  END IF;

  IF v_lead.email IS NOT NULL AND v_lead.email != '' THEN
    v_score := v_score + 5;
  END IF;

  SELECT COUNT(*) INTO v_visit_count FROM visits WHERE lead_id = p_lead_id;
  v_score := v_score + LEAST(v_visit_count * 5, 15);

  SELECT COUNT(*) INTO v_conv_count FROM conversations WHERE lead_id = p_lead_id;
  v_score := v_score + LEAST(v_conv_count * 2, 10);

  IF v_lead.last_activity_at < now() - interval '7 days' THEN
    v_score := GREATEST(v_score - 15, 0);
  END IF;

  v_score := LEAST(v_score, 100);
  UPDATE leads SET lead_score = v_score WHERE id = p_lead_id;
  RETURN v_score;
END;
$$;


ALTER FUNCTION "public"."calculate_lead_score"("p_lead_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."confirm_reservation"("p_reservation_id" "uuid", "p_payment_reference" "text") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
DECLARE
  v_res reservations%ROWTYPE;
  v_lead_id uuid;
BEGIN
  SELECT * INTO v_res FROM reservations WHERE id = p_reservation_id;
  IF NOT FOUND THEN RETURN jsonb_build_object('error', 'Reservation not found'); END IF;
  IF v_res.reservation_status != 'pending' THEN RETURN jsonb_build_object('error', 'Reservation already processed'); END IF;

  -- Update reservation
  UPDATE reservations SET reservation_status = 'paid', payment_reference = p_payment_reference, updated_at = now() WHERE id = p_reservation_id;

  -- Create CRM lead
  INSERT INTO leads (name, phone, email, source, status, property_id, preferred_location, notes)
  VALUES (v_res.customer_name, v_res.customer_phone, v_res.customer_email, 'website', 'booked', v_res.property_id,
    (SELECT area FROM properties WHERE id = v_res.property_id),
    'Online reservation #' || p_reservation_id::text || ' | Payment: ' || p_payment_reference)
  RETURNING id INTO v_lead_id;

  -- Update reservation with lead
  UPDATE reservations SET lead_id = v_lead_id WHERE id = p_reservation_id;

  -- Create booking
  INSERT INTO bookings (lead_id, property_id, room_id, bed_id, booking_status, monthly_rent, move_in_date, payment_status, notes)
  VALUES (v_lead_id, v_res.property_id, v_res.room_id, v_res.bed_id, 'confirmed', v_res.monthly_rent, v_res.move_in_date, 'partial', 'Online reservation fee paid');

  -- Update bed to booked
  IF v_res.bed_id IS NOT NULL THEN
    UPDATE beds SET status = 'booked' WHERE id = v_res.bed_id;
  END IF;

  -- Deactivate soft lock
  IF v_res.soft_lock_id IS NOT NULL THEN
    UPDATE soft_locks SET is_active = false WHERE id = v_res.soft_lock_id;
  END IF;

  RETURN jsonb_build_object('success', true, 'lead_id', v_lead_id, 'reservation_id', p_reservation_id);
END;
$$;


ALTER FUNCTION "public"."confirm_reservation"("p_reservation_id" "uuid", "p_payment_reference" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."create_overdue_notifications"() RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
DECLARE
  r RECORD;
BEGIN
  FOR r IN
    SELECT f.id, f.lead_id, f.agent_id, l.name as lead_name
    FROM follow_up_reminders f
    JOIN leads l ON l.id = f.lead_id
    WHERE f.is_completed = false
      AND f.reminder_date < now()
      AND f.agent_id IS NOT NULL
      AND NOT EXISTS (
        SELECT 1 FROM notifications n
        WHERE n.link = '/leads'
          AND n.title LIKE '%' || l.name || '%overdue%'
          AND n.created_at > now() - interval '4 hours'
      )
  LOOP
    INSERT INTO notifications (user_id, title, body, type, link)
    SELECT r.agent_id, 'Follow-up overdue: ' || r.lead_name,
           'A follow-up for ' || r.lead_name || ' is past due. Please take action.',
           'warning', '/leads'
    WHERE EXISTS (SELECT 1 FROM agents WHERE id = r.agent_id AND user_id IS NOT NULL);
  END LOOP;
END;
$$;


ALTER FUNCTION "public"."create_overdue_notifications"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."create_reservation_lock"("p_property_id" "uuid", "p_bed_id" "uuid", "p_room_id" "uuid", "p_customer_name" "text", "p_customer_phone" "text", "p_customer_email" "text" DEFAULT NULL::"text", "p_move_in_date" "date" DEFAULT NULL::"date", "p_room_type" "text" DEFAULT NULL::"text", "p_monthly_rent" numeric DEFAULT NULL::numeric) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
DECLARE
  v_lock_id uuid;
  v_reservation_id uuid;
  v_expires_at timestamptz;
BEGIN
  v_expires_at := now() + interval '10 minutes';

  -- Check bed is available
  IF NOT EXISTS (SELECT 1 FROM beds WHERE id = p_bed_id AND status = 'vacant') THEN
    RETURN jsonb_build_object('error', 'Bed is no longer available');
  END IF;

  -- Check no active lock exists
  IF EXISTS (SELECT 1 FROM soft_locks WHERE bed_id = p_bed_id AND is_active = true AND expires_at > now()) THEN
    RETURN jsonb_build_object('error', 'Bed is temporarily reserved by another user');
  END IF;

  -- Create soft lock
  INSERT INTO soft_locks (room_id, bed_id, lock_type, expires_at, notes)
  VALUES (p_room_id, p_bed_id, 'reservation_hold', v_expires_at, 'Customer reservation hold')
  RETURNING id INTO v_lock_id;

  -- Update bed status to reserved
  UPDATE beds SET status = 'reserved' WHERE id = p_bed_id;

  -- Create reservation
  INSERT INTO reservations (customer_name, customer_phone, customer_email, property_id, room_id, bed_id, move_in_date, room_type, monthly_rent, soft_lock_id, expires_at)
  VALUES (p_customer_name, p_customer_phone, p_customer_email, p_property_id, p_room_id, p_bed_id, COALESCE(p_move_in_date, CURRENT_DATE + 7), p_room_type, p_monthly_rent, v_lock_id, v_expires_at)
  RETURNING id INTO v_reservation_id;

  RETURN jsonb_build_object('reservation_id', v_reservation_id, 'lock_id', v_lock_id, 'expires_at', v_expires_at);
END;
$$;


ALTER FUNCTION "public"."create_reservation_lock"("p_property_id" "uuid", "p_bed_id" "uuid", "p_room_id" "uuid", "p_customer_name" "text", "p_customer_phone" "text", "p_customer_email" "text", "p_move_in_date" "date", "p_room_type" "text", "p_monthly_rent" numeric) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_property_effort"("p_property_id" "uuid") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
DECLARE
  result jsonb;
BEGIN
  SELECT jsonb_build_object(
    'total_leads', (SELECT COUNT(*) FROM leads WHERE property_id = p_property_id),
    'total_visits', (SELECT COUNT(*) FROM visits WHERE property_id = p_property_id),
    'completed_visits', (SELECT COUNT(*) FROM visits WHERE property_id = p_property_id AND outcome IS NOT NULL),
    'booked', (SELECT COUNT(*) FROM visits WHERE property_id = p_property_id AND outcome = 'booked'),
    'considering', (SELECT COUNT(*) FROM visits WHERE property_id = p_property_id AND outcome = 'considering'),
    'not_interested', (SELECT COUNT(*) FROM visits WHERE property_id = p_property_id AND outcome = 'not_interested')
  ) INTO result;
  RETURN result;
END;
$$;


ALTER FUNCTION "public"."get_property_effort"("p_property_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."handle_new_user"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
BEGIN
  INSERT INTO public.profiles (id, full_name)
  VALUES (NEW.id, COALESCE(NEW.raw_user_meta_data ->> 'full_name', NEW.raw_user_meta_data ->> 'name', NEW.email));
  RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."handle_new_user"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."has_role"("_role" "public"."app_role") RETURNS boolean
    LANGUAGE "sql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.user_roles
    WHERE user_id = auth.uid()
    AND role = _role
  );
$$;


ALTER FUNCTION "public"."has_role"("_role" "public"."app_role") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."log_bed_status_change"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
BEGIN
  IF OLD.status IS DISTINCT FROM NEW.status THEN
    INSERT INTO bed_status_log (bed_id, old_status, new_status)
    VALUES (NEW.id, OLD.status, NEW.status);
  END IF;
  RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."log_bed_status_change"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."log_lead_agent_change"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
BEGIN
  IF OLD.assigned_agent_id IS DISTINCT FROM NEW.assigned_agent_id THEN
    INSERT INTO public.activity_log (lead_id, agent_id, action, metadata)
    VALUES (NEW.id, NEW.assigned_agent_id, 'agent_reassigned', jsonb_build_object('from_agent', OLD.assigned_agent_id, 'to_agent', NEW.assigned_agent_id));
  END IF;
  RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."log_lead_agent_change"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."log_lead_status_change"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
BEGIN
  IF OLD.status IS DISTINCT FROM NEW.status THEN
    INSERT INTO public.activity_log (lead_id, agent_id, action, metadata)
    VALUES (NEW.id, NEW.assigned_agent_id, 'status_change', jsonb_build_object('from', OLD.status, 'to', NEW.status));
  END IF;
  RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."log_lead_status_change"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."log_visit_change"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    INSERT INTO public.activity_log (lead_id, agent_id, action, metadata)
    VALUES (NEW.lead_id, NEW.assigned_staff_id, 'visit_scheduled', jsonb_build_object('visit_id', NEW.id, 'property_id', NEW.property_id, 'scheduled_at', NEW.scheduled_at));
  ELSIF TG_OP = 'UPDATE' AND OLD.outcome IS DISTINCT FROM NEW.outcome AND NEW.outcome IS NOT NULL THEN
    INSERT INTO public.activity_log (lead_id, agent_id, action, metadata)
    VALUES (NEW.lead_id, NEW.assigned_staff_id, 'visit_outcome', jsonb_build_object('visit_id', NEW.id, 'outcome', NEW.outcome));
  END IF;
  RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."log_visit_change"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."match_beds_for_lead"("p_location" "text", "p_budget" numeric, "p_room_type" "text" DEFAULT NULL::"text") RETURNS TABLE("bed_id" "uuid", "bed_number" "text", "room_id" "uuid", "room_number" "text", "room_type" "text", "rent_per_bed" numeric, "property_id" "uuid", "property_name" "text", "property_area" "text", "match_score" integer)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
BEGIN
  RETURN QUERY
  SELECT
    b.id AS bed_id,
    b.bed_number,
    r.id AS room_id,
    r.room_number,
    r.room_type,
    r.rent_per_bed,
    p.id AS property_id,
    p.name AS property_name,
    p.area AS property_area,
    (
      -- Location match (40 pts)
      CASE WHEN lower(p.area) = lower(p_location) THEN 40
           WHEN lower(p.area) LIKE '%' || lower(p_location) || '%' THEN 25
           WHEN lower(p.city) = lower(p_location) THEN 10
           ELSE 0 END
      +
      -- Budget match (35 pts)
      CASE WHEN r.rent_per_bed IS NOT NULL AND p_budget > 0 THEN
        CASE WHEN r.rent_per_bed <= p_budget THEN 35
             WHEN r.rent_per_bed <= p_budget * 1.15 THEN 20
             WHEN r.rent_per_bed <= p_budget * 1.3 THEN 10
             ELSE 0 END
      ELSE 15 END
      +
      -- Room type match (15 pts)
      CASE WHEN p_room_type IS NOT NULL AND r.room_type = p_room_type THEN 15
           WHEN p_room_type IS NULL THEN 8
           ELSE 0 END
      +
      -- Availability bonus (10 pts)
      CASE WHEN b.status = 'vacant' THEN 10
           WHEN b.status = 'vacating_soon' THEN 5
           ELSE 0 END
    )::integer AS match_score
  FROM beds b
  JOIN rooms r ON r.id = b.room_id
  JOIN properties p ON p.id = r.property_id
  WHERE b.status IN ('vacant', 'vacating_soon')
    AND r.auto_locked = false
    AND p.is_active = true
  ORDER BY match_score DESC
  LIMIT 10;
END;
$$;


ALTER FUNCTION "public"."match_beds_for_lead"("p_location" "text", "p_budget" numeric, "p_room_type" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."on_booking_cancelled"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
BEGIN
  IF OLD.booking_status IS DISTINCT FROM NEW.booking_status AND NEW.booking_status = 'cancelled' THEN
    -- Release soft locks for this lead+room
    UPDATE public.soft_locks SET is_active = false
    WHERE lead_id = NEW.lead_id AND room_id = NEW.room_id AND is_active = true;

    -- Revert bed to vacant if it was booked
    IF NEW.bed_id IS NOT NULL THEN
      UPDATE public.beds SET status = 'vacant' WHERE id = NEW.bed_id AND status = 'booked';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."on_booking_cancelled"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."on_booking_confirmed"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
BEGIN
  IF OLD.booking_status IS DISTINCT FROM NEW.booking_status AND NEW.booking_status = 'confirmed' THEN
    IF NEW.bed_id IS NOT NULL THEN
      UPDATE public.beds SET status = 'booked' WHERE id = NEW.bed_id;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."on_booking_confirmed"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."on_room_status_confirm"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
BEGIN
  UPDATE rooms
  SET last_confirmed_at = now(),
      auto_locked = false,
      status = NEW.status
  WHERE id = NEW.room_id;
  RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."on_room_status_confirm"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."on_visit_booked"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
BEGIN
  IF TG_OP = 'UPDATE' AND OLD.outcome IS DISTINCT FROM NEW.outcome AND NEW.outcome = 'booked' THEN
    -- Create pending booking
    INSERT INTO public.bookings (lead_id, property_id, room_id, bed_id, visit_id, booking_status, booked_by)
    VALUES (NEW.lead_id, NEW.property_id, NEW.room_id, NEW.bed_id, NEW.id, 'pending', NEW.assigned_staff_id);

    -- Create pre_booking soft lock (24h) if bed is specified
    IF NEW.bed_id IS NOT NULL THEN
      INSERT INTO public.soft_locks (room_id, bed_id, lead_id, lock_type, locked_by, expires_at, notes)
      VALUES (NEW.room_id, NEW.bed_id, NEW.lead_id, 'pre_booking', NEW.assigned_staff_id, now() + interval '24 hours', 'Auto-locked from visit booking');
    END IF;

    -- Update lead status to booked
    UPDATE public.leads SET status = 'booked' WHERE id = NEW.lead_id;
  END IF;
  RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."on_visit_booked"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."recalculate_all_lead_scores"() RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
DECLARE
  v_lead_id uuid;
BEGIN
  FOR v_lead_id IN SELECT id FROM leads LOOP
    PERFORM calculate_lead_score(v_lead_id);
  END LOOP;
END;
$$;


ALTER FUNCTION "public"."recalculate_all_lead_scores"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."route_lead_to_zone"("p_location" "text") RETURNS TABLE("zone_id" "uuid", "zone_name" "text", "queue_id" "uuid", "assigned_agent_id" "uuid")
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
DECLARE
  v_zone zones%ROWTYPE;
  v_queue team_queues%ROWTYPE;
  v_agent_id uuid;
  v_next_idx integer;
BEGIN
  -- Find matching zone by area overlap
  SELECT z.* INTO v_zone
  FROM zones z
  WHERE z.is_active = true
    AND EXISTS (
      SELECT 1 FROM unnest(z.areas) a
      WHERE lower(p_location) LIKE '%' || lower(a) || '%'
    )
  LIMIT 1;

  IF v_zone.id IS NULL THEN
    -- No zone match, return nulls
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::uuid, NULL::uuid;
    RETURN;
  END IF;

  -- Find active queue for zone
  SELECT tq.* INTO v_queue
  FROM team_queues tq
  WHERE tq.zone_id = v_zone.id AND tq.is_active = true
  LIMIT 1;

  IF v_queue.id IS NOT NULL AND array_length(v_queue.member_ids, 1) > 0 THEN
    -- Round-robin assignment
    v_next_idx := (v_queue.last_assigned_idx % array_length(v_queue.member_ids, 1)) + 1;
    v_agent_id := v_queue.member_ids[v_next_idx];
    UPDATE team_queues SET last_assigned_idx = v_next_idx WHERE id = v_queue.id;
  ELSE
    v_agent_id := v_zone.manager_id;
  END IF;

  RETURN QUERY SELECT v_zone.id, v_zone.name, v_queue.id, v_agent_id;
END;
$$;


ALTER FUNCTION "public"."route_lead_to_zone"("p_location" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."update_updated_at_column"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO 'public'
    AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."update_updated_at_column"() OWNER TO "postgres";

SET default_tablespace = '';

SET default_table_access_method = "heap";


CREATE TABLE IF NOT EXISTS "public"."activity_log" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "lead_id" "uuid" NOT NULL,
    "agent_id" "uuid",
    "action" "text" NOT NULL,
    "metadata" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."activity_log" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."agents" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid",
    "name" "text" NOT NULL,
    "email" "text",
    "phone" "text",
    "is_active" boolean DEFAULT true NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "zone_id" "uuid",
    "role" "text" DEFAULT 'agent'::"text" NOT NULL
);


ALTER TABLE "public"."agents" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."bed_status_log" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "bed_id" "uuid" NOT NULL,
    "old_status" "public"."bed_status",
    "new_status" "public"."bed_status" NOT NULL,
    "changed_by" "text",
    "notes" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."bed_status_log" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."beds" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "room_id" "uuid" NOT NULL,
    "bed_number" "text" NOT NULL,
    "status" "public"."bed_status" DEFAULT 'vacant'::"public"."bed_status" NOT NULL,
    "current_tenant_name" "text",
    "current_rent" numeric,
    "move_in_date" "date",
    "move_out_date" "date",
    "notes" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."beds" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."bookings" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "lead_id" "uuid" NOT NULL,
    "property_id" "uuid",
    "room_id" "uuid",
    "bed_id" "uuid",
    "visit_id" "uuid",
    "booking_status" "public"."booking_status" DEFAULT 'pending'::"public"."booking_status" NOT NULL,
    "monthly_rent" numeric,
    "security_deposit" numeric,
    "move_in_date" "date",
    "move_out_date" "date",
    "payment_status" "public"."payment_status" DEFAULT 'unpaid'::"public"."payment_status" NOT NULL,
    "notes" "text",
    "booked_by" "uuid",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."bookings" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."conversations" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "lead_id" "uuid" NOT NULL,
    "agent_id" "uuid",
    "message" "text" NOT NULL,
    "direction" "text" NOT NULL,
    "channel" "text" DEFAULT 'whatsapp'::"text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "context_type" "text" DEFAULT 'lead'::"text",
    "context_id" "uuid",
    "is_pinned" boolean DEFAULT false NOT NULL,
    CONSTRAINT "conversations_direction_check" CHECK (("direction" = ANY (ARRAY['inbound'::"text", 'outbound'::"text"])))
);


ALTER TABLE "public"."conversations" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."escalations" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "type" "text" DEFAULT 'general'::"text" NOT NULL,
    "entity_type" "text" NOT NULL,
    "entity_id" "uuid" NOT NULL,
    "zone_id" "uuid",
    "raised_by" "uuid",
    "assigned_to" "uuid",
    "status" "text" DEFAULT 'open'::"text" NOT NULL,
    "priority" "text" DEFAULT 'medium'::"text" NOT NULL,
    "description" "text",
    "resolved_at" timestamp with time zone,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."escalations" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."follow_up_reminders" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "lead_id" "uuid" NOT NULL,
    "agent_id" "uuid",
    "reminder_date" timestamp with time zone NOT NULL,
    "is_completed" boolean DEFAULT false NOT NULL,
    "note" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."follow_up_reminders" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."handoffs" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "lead_id" "uuid" NOT NULL,
    "from_agent_id" "uuid",
    "to_agent_id" "uuid",
    "zone_id" "uuid",
    "reason" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."handoffs" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."landmarks" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "name" "text" NOT NULL,
    "type" "text" DEFAULT 'tech_park'::"text" NOT NULL,
    "city" "text" DEFAULT 'Bangalore'::"text" NOT NULL,
    "area" "text",
    "latitude" numeric,
    "longitude" numeric,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."landmarks" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."leads" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "name" "text" NOT NULL,
    "phone" "text" NOT NULL,
    "email" "text",
    "source" "public"."lead_source" DEFAULT 'website'::"public"."lead_source" NOT NULL,
    "status" "public"."pipeline_stage" DEFAULT 'new'::"public"."pipeline_stage" NOT NULL,
    "assigned_agent_id" "uuid",
    "budget" "text",
    "preferred_location" "text",
    "notes" "text",
    "property_id" "uuid",
    "first_response_time_min" integer,
    "next_follow_up" timestamp with time zone,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "last_activity_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "lead_score" integer DEFAULT 0,
    "tags" "text"[] DEFAULT '{}'::"text"[]
);


ALTER TABLE "public"."leads" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."message_templates" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "name" "text" NOT NULL,
    "body" "text" NOT NULL,
    "channel" "text" DEFAULT 'whatsapp'::"text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."message_templates" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."notifications" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "type" "text" DEFAULT 'info'::"text" NOT NULL,
    "title" "text" NOT NULL,
    "body" "text" DEFAULT ''::"text" NOT NULL,
    "link" "text",
    "is_read" boolean DEFAULT false NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."notifications" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."owners" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid",
    "name" "text" NOT NULL,
    "phone" "text" NOT NULL,
    "email" "text",
    "company_name" "text",
    "notes" "text",
    "is_active" boolean DEFAULT true NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."owners" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."profiles" (
    "id" "uuid" NOT NULL,
    "full_name" "text",
    "avatar_url" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."profiles" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."properties" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "name" "text" NOT NULL,
    "address" "text",
    "city" "text",
    "area" "text",
    "price_range" "text",
    "is_active" boolean DEFAULT true NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "owner_id" "uuid",
    "property_manager" "text",
    "total_rooms" integer DEFAULT 0,
    "total_beds" integer DEFAULT 0,
    "amenities" "text"[] DEFAULT '{}'::"text"[],
    "gender_allowed" "text" DEFAULT 'any'::"text",
    "google_maps_link" "text",
    "photos" "text"[] DEFAULT '{}'::"text"[],
    "virtual_tour_link" "text",
    "zone_id" "uuid",
    "latitude" numeric,
    "longitude" numeric,
    "description" "text",
    "rating" numeric DEFAULT 4.5,
    "total_reviews" integer DEFAULT 0,
    "is_verified" boolean DEFAULT false
);


ALTER TABLE "public"."properties" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."reservations" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "customer_name" "text" NOT NULL,
    "customer_phone" "text" NOT NULL,
    "customer_email" "text",
    "property_id" "uuid" NOT NULL,
    "room_id" "uuid",
    "bed_id" "uuid",
    "move_in_date" "date" NOT NULL,
    "room_type" "text",
    "monthly_rent" numeric,
    "reservation_fee" numeric DEFAULT 1000,
    "reservation_status" "text" DEFAULT 'pending'::"text" NOT NULL,
    "payment_reference" "text",
    "lead_id" "uuid",
    "soft_lock_id" "uuid",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "expires_at" timestamp with time zone
);


ALTER TABLE "public"."reservations" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."room_status_log" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "room_id" "uuid" NOT NULL,
    "status" "public"."room_status" NOT NULL,
    "confirmed_by" "uuid",
    "rent_updated" boolean DEFAULT false NOT NULL,
    "notes" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."room_status_log" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."rooms" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "property_id" "uuid" NOT NULL,
    "room_number" "text" NOT NULL,
    "floor" "text",
    "bed_count" integer DEFAULT 1 NOT NULL,
    "status" "public"."room_status" DEFAULT 'vacant'::"public"."room_status" NOT NULL,
    "vacating_date" "date",
    "actual_rent" numeric,
    "expected_rent" numeric,
    "min_acceptable_rent" numeric,
    "amenities" "text"[],
    "room_type" "text",
    "last_confirmed_at" timestamp with time zone DEFAULT "now"(),
    "auto_locked" boolean DEFAULT false NOT NULL,
    "notes" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "room_code" "text",
    "bathroom_type" "text",
    "furnishing" "text",
    "rent_per_bed" numeric
);


ALTER TABLE "public"."rooms" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."soft_locks" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "room_id" "uuid" NOT NULL,
    "lead_id" "uuid",
    "lock_type" "public"."lock_type" NOT NULL,
    "locked_by" "uuid",
    "locked_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "expires_at" timestamp with time zone NOT NULL,
    "is_active" boolean DEFAULT true NOT NULL,
    "notes" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "bed_id" "uuid"
);


ALTER TABLE "public"."soft_locks" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."team_queues" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "zone_id" "uuid" NOT NULL,
    "team_name" "text" NOT NULL,
    "owner_agent_id" "uuid",
    "member_ids" "uuid"[] DEFAULT '{}'::"uuid"[] NOT NULL,
    "dispatch_rule" "text" DEFAULT 'round_robin'::"text" NOT NULL,
    "last_assigned_idx" integer DEFAULT 0 NOT NULL,
    "is_active" boolean DEFAULT true NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."team_queues" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."user_roles" (
    "user_id" "uuid",
    "role" "public"."app_role" NOT NULL
);


ALTER TABLE "public"."user_roles" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."visits" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "lead_id" "uuid" NOT NULL,
    "property_id" "uuid" NOT NULL,
    "assigned_staff_id" "uuid",
    "scheduled_at" timestamp with time zone NOT NULL,
    "confirmed" boolean DEFAULT false NOT NULL,
    "outcome" "public"."visit_outcome",
    "notes" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "room_id" "uuid",
    "bed_id" "uuid"
);


ALTER TABLE "public"."visits" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."zones" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "name" "text" NOT NULL,
    "city" "text" DEFAULT 'Bangalore'::"text" NOT NULL,
    "areas" "text"[] DEFAULT '{}'::"text"[] NOT NULL,
    "manager_id" "uuid",
    "color" "text" DEFAULT '#6366f1'::"text",
    "is_active" boolean DEFAULT true NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."zones" OWNER TO "postgres";


ALTER TABLE ONLY "public"."activity_log"
    ADD CONSTRAINT "activity_log_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."agents"
    ADD CONSTRAINT "agents_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."bed_status_log"
    ADD CONSTRAINT "bed_status_log_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."beds"
    ADD CONSTRAINT "beds_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."bookings"
    ADD CONSTRAINT "bookings_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."conversations"
    ADD CONSTRAINT "conversations_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."escalations"
    ADD CONSTRAINT "escalations_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."follow_up_reminders"
    ADD CONSTRAINT "follow_up_reminders_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."handoffs"
    ADD CONSTRAINT "handoffs_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."landmarks"
    ADD CONSTRAINT "landmarks_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."leads"
    ADD CONSTRAINT "leads_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."message_templates"
    ADD CONSTRAINT "message_templates_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."notifications"
    ADD CONSTRAINT "notifications_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."owners"
    ADD CONSTRAINT "owners_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."profiles"
    ADD CONSTRAINT "profiles_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."properties"
    ADD CONSTRAINT "properties_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."reservations"
    ADD CONSTRAINT "reservations_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."room_status_log"
    ADD CONSTRAINT "room_status_log_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."rooms"
    ADD CONSTRAINT "rooms_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."soft_locks"
    ADD CONSTRAINT "soft_locks_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."team_queues"
    ADD CONSTRAINT "team_queues_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."user_roles"
    ADD CONSTRAINT "user_roles_user_id_role_key" UNIQUE ("user_id", "role");



ALTER TABLE ONLY "public"."visits"
    ADD CONSTRAINT "visits_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."zones"
    ADD CONSTRAINT "zones_pkey" PRIMARY KEY ("id");



CREATE INDEX "idx_activity_log_lead" ON "public"."activity_log" USING "btree" ("lead_id");



CREATE INDEX "idx_agents_zone" ON "public"."agents" USING "btree" ("zone_id");



CREATE INDEX "idx_beds_room" ON "public"."beds" USING "btree" ("room_id");



CREATE INDEX "idx_beds_room_status" ON "public"."beds" USING "btree" ("room_id", "status");



CREATE INDEX "idx_beds_status" ON "public"."beds" USING "btree" ("status");



CREATE INDEX "idx_bookings_lead" ON "public"."bookings" USING "btree" ("lead_id");



CREATE INDEX "idx_bookings_status" ON "public"."bookings" USING "btree" ("booking_status");



CREATE INDEX "idx_conversations_context" ON "public"."conversations" USING "btree" ("context_type", "context_id");



CREATE INDEX "idx_conversations_created" ON "public"."conversations" USING "btree" ("created_at" DESC);



CREATE INDEX "idx_conversations_lead" ON "public"."conversations" USING "btree" ("lead_id");



CREATE INDEX "idx_conversations_lead_created" ON "public"."conversations" USING "btree" ("lead_id", "created_at");



CREATE INDEX "idx_escalations_status" ON "public"."escalations" USING "btree" ("status") WHERE ("status" = 'open'::"text");



CREATE INDEX "idx_follow_ups_date" ON "public"."follow_up_reminders" USING "btree" ("reminder_date") WHERE ("is_completed" = false);



CREATE INDEX "idx_handoffs_lead" ON "public"."handoffs" USING "btree" ("lead_id");



CREATE INDEX "idx_landmarks_city" ON "public"."landmarks" USING "btree" ("city");



CREATE INDEX "idx_landmarks_type" ON "public"."landmarks" USING "btree" ("type");



CREATE INDEX "idx_leads_agent" ON "public"."leads" USING "btree" ("assigned_agent_id");



CREATE INDEX "idx_leads_assigned_agent" ON "public"."leads" USING "btree" ("assigned_agent_id");



CREATE INDEX "idx_leads_created" ON "public"."leads" USING "btree" ("created_at" DESC);



CREATE INDEX "idx_leads_created_at" ON "public"."leads" USING "btree" ("created_at" DESC);



CREATE INDEX "idx_leads_preferred_location" ON "public"."leads" USING "btree" ("preferred_location");



CREATE INDEX "idx_leads_score" ON "public"."leads" USING "btree" ("lead_score" DESC);



CREATE INDEX "idx_leads_source" ON "public"."leads" USING "btree" ("source");



CREATE INDEX "idx_leads_status" ON "public"."leads" USING "btree" ("status");



CREATE INDEX "idx_properties_active" ON "public"."properties" USING "btree" ("is_active");



CREATE INDEX "idx_properties_active_rating" ON "public"."properties" USING "btree" ("is_active", "rating" DESC NULLS LAST);



CREATE INDEX "idx_properties_area" ON "public"."properties" USING "btree" ("area");



CREATE INDEX "idx_properties_city" ON "public"."properties" USING "btree" ("city");



CREATE INDEX "idx_properties_city_area_active" ON "public"."properties" USING "btree" ("city", "area", "is_active");



CREATE INDEX "idx_properties_coords" ON "public"."properties" USING "btree" ("latitude", "longitude") WHERE ("latitude" IS NOT NULL);



CREATE INDEX "idx_properties_zone" ON "public"."properties" USING "btree" ("zone_id");



CREATE INDEX "idx_reminders_date" ON "public"."follow_up_reminders" USING "btree" ("reminder_date");



CREATE INDEX "idx_reminders_lead" ON "public"."follow_up_reminders" USING "btree" ("lead_id");



CREATE INDEX "idx_reservations_property" ON "public"."reservations" USING "btree" ("property_id");



CREATE INDEX "idx_reservations_status" ON "public"."reservations" USING "btree" ("reservation_status");



CREATE INDEX "idx_rooms_property" ON "public"."rooms" USING "btree" ("property_id");



CREATE INDEX "idx_rooms_property_status" ON "public"."rooms" USING "btree" ("property_id", "status");



CREATE INDEX "idx_rooms_status" ON "public"."rooms" USING "btree" ("status");



CREATE INDEX "idx_soft_locks_active" ON "public"."soft_locks" USING "btree" ("is_active", "expires_at");



CREATE INDEX "idx_visits_lead" ON "public"."visits" USING "btree" ("lead_id");



CREATE INDEX "idx_visits_property" ON "public"."visits" USING "btree" ("property_id");



CREATE INDEX "idx_visits_scheduled" ON "public"."visits" USING "btree" ("scheduled_at");



CREATE OR REPLACE TRIGGER "auto_create_beds_trigger" AFTER INSERT ON "public"."rooms" FOR EACH ROW EXECUTE FUNCTION "public"."auto_create_beds"();



CREATE OR REPLACE TRIGGER "bed_status_change_trigger" AFTER UPDATE ON "public"."beds" FOR EACH ROW EXECUTE FUNCTION "public"."log_bed_status_change"();



CREATE OR REPLACE TRIGGER "lead_auto_score" AFTER INSERT OR UPDATE OF "status", "first_response_time_min", "budget", "email", "last_activity_at" ON "public"."leads" FOR EACH ROW EXECUTE FUNCTION "public"."auto_score_lead"();



CREATE OR REPLACE TRIGGER "room_status_confirm_trigger" AFTER INSERT ON "public"."room_status_log" FOR EACH ROW EXECUTE FUNCTION "public"."on_room_status_confirm"();



CREATE OR REPLACE TRIGGER "trg_auto_create_beds" AFTER INSERT ON "public"."rooms" FOR EACH ROW EXECUTE FUNCTION "public"."auto_create_beds"();



CREATE OR REPLACE TRIGGER "trg_booking_cancelled" AFTER UPDATE ON "public"."bookings" FOR EACH ROW EXECUTE FUNCTION "public"."on_booking_cancelled"();



CREATE OR REPLACE TRIGGER "trg_booking_confirmed" AFTER UPDATE ON "public"."bookings" FOR EACH ROW EXECUTE FUNCTION "public"."on_booking_confirmed"();



CREATE OR REPLACE TRIGGER "trg_lead_agent_change" AFTER UPDATE ON "public"."leads" FOR EACH ROW EXECUTE FUNCTION "public"."log_lead_agent_change"();



CREATE OR REPLACE TRIGGER "trg_lead_status_change" AFTER UPDATE ON "public"."leads" FOR EACH ROW EXECUTE FUNCTION "public"."log_lead_status_change"();



CREATE OR REPLACE TRIGGER "trg_log_bed_status" AFTER UPDATE ON "public"."beds" FOR EACH ROW EXECUTE FUNCTION "public"."log_bed_status_change"();



CREATE OR REPLACE TRIGGER "trg_log_lead_agent" AFTER UPDATE ON "public"."leads" FOR EACH ROW EXECUTE FUNCTION "public"."log_lead_agent_change"();



CREATE OR REPLACE TRIGGER "trg_log_lead_status" AFTER UPDATE ON "public"."leads" FOR EACH ROW EXECUTE FUNCTION "public"."log_lead_status_change"();



CREATE OR REPLACE TRIGGER "trg_log_visit" AFTER INSERT OR UPDATE ON "public"."visits" FOR EACH ROW EXECUTE FUNCTION "public"."log_visit_change"();



CREATE OR REPLACE TRIGGER "trg_room_status_confirm" AFTER INSERT ON "public"."room_status_log" FOR EACH ROW EXECUTE FUNCTION "public"."on_room_status_confirm"();



CREATE OR REPLACE TRIGGER "trg_visit_booked" AFTER UPDATE ON "public"."visits" FOR EACH ROW EXECUTE FUNCTION "public"."on_visit_booked"();



CREATE OR REPLACE TRIGGER "trg_visit_change" AFTER INSERT OR UPDATE ON "public"."visits" FOR EACH ROW EXECUTE FUNCTION "public"."log_visit_change"();



CREATE OR REPLACE TRIGGER "update_agents_updated_at" BEFORE UPDATE ON "public"."agents" FOR EACH ROW EXECUTE FUNCTION "public"."update_updated_at_column"();



CREATE OR REPLACE TRIGGER "update_beds_updated_at" BEFORE UPDATE ON "public"."beds" FOR EACH ROW EXECUTE FUNCTION "public"."update_updated_at_column"();



CREATE OR REPLACE TRIGGER "update_bookings_updated_at" BEFORE UPDATE ON "public"."bookings" FOR EACH ROW EXECUTE FUNCTION "public"."update_updated_at_column"();



CREATE OR REPLACE TRIGGER "update_leads_updated_at" BEFORE UPDATE ON "public"."leads" FOR EACH ROW EXECUTE FUNCTION "public"."update_updated_at_column"();



CREATE OR REPLACE TRIGGER "update_owners_updated_at" BEFORE UPDATE ON "public"."owners" FOR EACH ROW EXECUTE FUNCTION "public"."update_updated_at_column"();



CREATE OR REPLACE TRIGGER "update_rooms_updated_at" BEFORE UPDATE ON "public"."rooms" FOR EACH ROW EXECUTE FUNCTION "public"."update_updated_at_column"();



CREATE OR REPLACE TRIGGER "update_visits_updated_at" BEFORE UPDATE ON "public"."visits" FOR EACH ROW EXECUTE FUNCTION "public"."update_updated_at_column"();



ALTER TABLE ONLY "public"."activity_log"
    ADD CONSTRAINT "activity_log_agent_id_fkey" FOREIGN KEY ("agent_id") REFERENCES "public"."agents"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."activity_log"
    ADD CONSTRAINT "activity_log_lead_id_fkey" FOREIGN KEY ("lead_id") REFERENCES "public"."leads"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."agents"
    ADD CONSTRAINT "agents_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."agents"
    ADD CONSTRAINT "agents_zone_id_fkey" FOREIGN KEY ("zone_id") REFERENCES "public"."zones"("id");



ALTER TABLE ONLY "public"."bed_status_log"
    ADD CONSTRAINT "bed_status_log_bed_id_fkey" FOREIGN KEY ("bed_id") REFERENCES "public"."beds"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."beds"
    ADD CONSTRAINT "beds_room_id_fkey" FOREIGN KEY ("room_id") REFERENCES "public"."rooms"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."bookings"
    ADD CONSTRAINT "bookings_bed_id_fkey" FOREIGN KEY ("bed_id") REFERENCES "public"."beds"("id");



ALTER TABLE ONLY "public"."bookings"
    ADD CONSTRAINT "bookings_booked_by_fkey" FOREIGN KEY ("booked_by") REFERENCES "public"."agents"("id");



ALTER TABLE ONLY "public"."bookings"
    ADD CONSTRAINT "bookings_lead_id_fkey" FOREIGN KEY ("lead_id") REFERENCES "public"."leads"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."bookings"
    ADD CONSTRAINT "bookings_property_id_fkey" FOREIGN KEY ("property_id") REFERENCES "public"."properties"("id");



ALTER TABLE ONLY "public"."bookings"
    ADD CONSTRAINT "bookings_room_id_fkey" FOREIGN KEY ("room_id") REFERENCES "public"."rooms"("id");



ALTER TABLE ONLY "public"."bookings"
    ADD CONSTRAINT "bookings_visit_id_fkey" FOREIGN KEY ("visit_id") REFERENCES "public"."visits"("id");



ALTER TABLE ONLY "public"."conversations"
    ADD CONSTRAINT "conversations_agent_id_fkey" FOREIGN KEY ("agent_id") REFERENCES "public"."agents"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."conversations"
    ADD CONSTRAINT "conversations_lead_id_fkey" FOREIGN KEY ("lead_id") REFERENCES "public"."leads"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."escalations"
    ADD CONSTRAINT "escalations_assigned_to_fkey" FOREIGN KEY ("assigned_to") REFERENCES "public"."agents"("id");



ALTER TABLE ONLY "public"."escalations"
    ADD CONSTRAINT "escalations_raised_by_fkey" FOREIGN KEY ("raised_by") REFERENCES "public"."agents"("id");



ALTER TABLE ONLY "public"."escalations"
    ADD CONSTRAINT "escalations_zone_id_fkey" FOREIGN KEY ("zone_id") REFERENCES "public"."zones"("id");



ALTER TABLE ONLY "public"."follow_up_reminders"
    ADD CONSTRAINT "follow_up_reminders_agent_id_fkey" FOREIGN KEY ("agent_id") REFERENCES "public"."agents"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."follow_up_reminders"
    ADD CONSTRAINT "follow_up_reminders_lead_id_fkey" FOREIGN KEY ("lead_id") REFERENCES "public"."leads"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."handoffs"
    ADD CONSTRAINT "handoffs_from_agent_id_fkey" FOREIGN KEY ("from_agent_id") REFERENCES "public"."agents"("id");



ALTER TABLE ONLY "public"."handoffs"
    ADD CONSTRAINT "handoffs_lead_id_fkey" FOREIGN KEY ("lead_id") REFERENCES "public"."leads"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."handoffs"
    ADD CONSTRAINT "handoffs_to_agent_id_fkey" FOREIGN KEY ("to_agent_id") REFERENCES "public"."agents"("id");



ALTER TABLE ONLY "public"."handoffs"
    ADD CONSTRAINT "handoffs_zone_id_fkey" FOREIGN KEY ("zone_id") REFERENCES "public"."zones"("id");



ALTER TABLE ONLY "public"."leads"
    ADD CONSTRAINT "leads_assigned_agent_id_fkey" FOREIGN KEY ("assigned_agent_id") REFERENCES "public"."agents"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."leads"
    ADD CONSTRAINT "leads_property_id_fkey" FOREIGN KEY ("property_id") REFERENCES "public"."properties"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."owners"
    ADD CONSTRAINT "owners_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."profiles"
    ADD CONSTRAINT "profiles_id_fkey" FOREIGN KEY ("id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."properties"
    ADD CONSTRAINT "properties_owner_id_fkey" FOREIGN KEY ("owner_id") REFERENCES "public"."owners"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."properties"
    ADD CONSTRAINT "properties_zone_id_fkey" FOREIGN KEY ("zone_id") REFERENCES "public"."zones"("id");



ALTER TABLE ONLY "public"."reservations"
    ADD CONSTRAINT "reservations_bed_id_fkey" FOREIGN KEY ("bed_id") REFERENCES "public"."beds"("id");



ALTER TABLE ONLY "public"."reservations"
    ADD CONSTRAINT "reservations_lead_id_fkey" FOREIGN KEY ("lead_id") REFERENCES "public"."leads"("id");



ALTER TABLE ONLY "public"."reservations"
    ADD CONSTRAINT "reservations_property_id_fkey" FOREIGN KEY ("property_id") REFERENCES "public"."properties"("id");



ALTER TABLE ONLY "public"."reservations"
    ADD CONSTRAINT "reservations_room_id_fkey" FOREIGN KEY ("room_id") REFERENCES "public"."rooms"("id");



ALTER TABLE ONLY "public"."reservations"
    ADD CONSTRAINT "reservations_soft_lock_id_fkey" FOREIGN KEY ("soft_lock_id") REFERENCES "public"."soft_locks"("id");



ALTER TABLE ONLY "public"."room_status_log"
    ADD CONSTRAINT "room_status_log_confirmed_by_fkey" FOREIGN KEY ("confirmed_by") REFERENCES "public"."owners"("id");



ALTER TABLE ONLY "public"."room_status_log"
    ADD CONSTRAINT "room_status_log_room_id_fkey" FOREIGN KEY ("room_id") REFERENCES "public"."rooms"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."rooms"
    ADD CONSTRAINT "rooms_property_id_fkey" FOREIGN KEY ("property_id") REFERENCES "public"."properties"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."soft_locks"
    ADD CONSTRAINT "soft_locks_bed_id_fkey" FOREIGN KEY ("bed_id") REFERENCES "public"."beds"("id");



ALTER TABLE ONLY "public"."soft_locks"
    ADD CONSTRAINT "soft_locks_lead_id_fkey" FOREIGN KEY ("lead_id") REFERENCES "public"."leads"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."soft_locks"
    ADD CONSTRAINT "soft_locks_locked_by_fkey" FOREIGN KEY ("locked_by") REFERENCES "public"."agents"("id");



ALTER TABLE ONLY "public"."soft_locks"
    ADD CONSTRAINT "soft_locks_room_id_fkey" FOREIGN KEY ("room_id") REFERENCES "public"."rooms"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."team_queues"
    ADD CONSTRAINT "team_queues_owner_agent_id_fkey" FOREIGN KEY ("owner_agent_id") REFERENCES "public"."agents"("id");



ALTER TABLE ONLY "public"."team_queues"
    ADD CONSTRAINT "team_queues_zone_id_fkey" FOREIGN KEY ("zone_id") REFERENCES "public"."zones"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."user_roles"
    ADD CONSTRAINT "user_roles_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."visits"
    ADD CONSTRAINT "visits_assigned_staff_id_fkey" FOREIGN KEY ("assigned_staff_id") REFERENCES "public"."agents"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."visits"
    ADD CONSTRAINT "visits_bed_id_fkey" FOREIGN KEY ("bed_id") REFERENCES "public"."beds"("id");



ALTER TABLE ONLY "public"."visits"
    ADD CONSTRAINT "visits_lead_id_fkey" FOREIGN KEY ("lead_id") REFERENCES "public"."leads"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."visits"
    ADD CONSTRAINT "visits_property_id_fkey" FOREIGN KEY ("property_id") REFERENCES "public"."properties"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."visits"
    ADD CONSTRAINT "visits_room_id_fkey" FOREIGN KEY ("room_id") REFERENCES "public"."rooms"("id");



ALTER TABLE ONLY "public"."zones"
    ADD CONSTRAINT "zones_manager_id_fkey" FOREIGN KEY ("manager_id") REFERENCES "public"."agents"("id");



CREATE POLICY "Admins can manage all roles" ON "public"."user_roles" TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."user_roles" "user_roles_1"
  WHERE (("user_roles_1"."user_id" = "auth"."uid"()) AND ("user_roles_1"."role" = 'admin'::"public"."app_role")))));



CREATE POLICY "Admins can manage roles" ON "public"."user_roles" TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."user_roles" "ur"
  WHERE (("ur"."user_id" = "auth"."uid"()) AND ("ur"."role" = 'admin'::"public"."app_role")))));



CREATE POLICY "Anon insert conversations" ON "public"."conversations" FOR INSERT TO "authenticated", "anon" WITH CHECK (true);



CREATE POLICY "Anon insert leads" ON "public"."leads" FOR INSERT TO "authenticated", "anon" WITH CHECK (true);



CREATE POLICY "Anon read activity_log" ON "public"."activity_log" FOR SELECT TO "anon" USING (true);



CREATE POLICY "Anon read agents" ON "public"."agents" FOR SELECT TO "anon" USING (true);



CREATE POLICY "Anon read bed_status_log" ON "public"."bed_status_log" FOR SELECT USING (true);



CREATE POLICY "Anon read beds" ON "public"."beds" FOR SELECT USING (true);



CREATE POLICY "Anon read bookings" ON "public"."bookings" FOR SELECT USING (true);



CREATE POLICY "Anon read conversations" ON "public"."conversations" FOR SELECT TO "anon" USING (true);



CREATE POLICY "Anon read leads" ON "public"."leads" FOR SELECT TO "anon" USING (true);



CREATE POLICY "Anon read owners" ON "public"."owners" FOR SELECT USING (true);



CREATE POLICY "Anon read properties" ON "public"."properties" FOR SELECT TO "anon" USING (true);



CREATE POLICY "Anon read reminders" ON "public"."follow_up_reminders" FOR SELECT TO "anon" USING (true);



CREATE POLICY "Anon read room_status_log" ON "public"."room_status_log" FOR SELECT USING (true);



CREATE POLICY "Anon read rooms" ON "public"."rooms" FOR SELECT USING (true);



CREATE POLICY "Anon read soft_locks" ON "public"."soft_locks" FOR SELECT USING (true);



CREATE POLICY "Anon read visits" ON "public"."visits" FOR SELECT TO "anon" USING (true);



CREATE POLICY "Anyone insert reservations" ON "public"."reservations" FOR INSERT WITH CHECK (true);



CREATE POLICY "Anyone read escalations" ON "public"."escalations" FOR SELECT USING (true);



CREATE POLICY "Anyone read handoffs" ON "public"."handoffs" FOR SELECT USING (true);



CREATE POLICY "Anyone read landmarks" ON "public"."landmarks" FOR SELECT USING (true);



CREATE POLICY "Anyone read reservations" ON "public"."reservations" FOR SELECT USING (true);



CREATE POLICY "Anyone read team_queues" ON "public"."team_queues" FOR SELECT USING (true);



CREATE POLICY "Anyone read zones" ON "public"."zones" FOR SELECT USING (true);



CREATE POLICY "Anyone update reservations" ON "public"."reservations" FOR UPDATE USING (true) WITH CHECK (true);



CREATE POLICY "Auth delete team_queues" ON "public"."team_queues" FOR DELETE USING (true);



CREATE POLICY "Auth delete zones" ON "public"."zones" FOR DELETE USING (true);



CREATE POLICY "Auth insert handoffs" ON "public"."handoffs" FOR INSERT WITH CHECK (true);



CREATE POLICY "Auth manage escalations" ON "public"."escalations" FOR INSERT WITH CHECK (true);



CREATE POLICY "Auth manage landmarks" ON "public"."landmarks" FOR INSERT TO "authenticated" WITH CHECK (true);



CREATE POLICY "Auth manage team_queues" ON "public"."team_queues" FOR INSERT WITH CHECK (true);



CREATE POLICY "Auth manage zones" ON "public"."zones" FOR INSERT WITH CHECK (true);



CREATE POLICY "Auth update escalations" ON "public"."escalations" FOR UPDATE USING (true) WITH CHECK (true);



CREATE POLICY "Auth update team_queues" ON "public"."team_queues" FOR UPDATE USING (true) WITH CHECK (true);



CREATE POLICY "Auth update zones" ON "public"."zones" FOR UPDATE USING (true) WITH CHECK (true);



CREATE POLICY "Auth users delete agents" ON "public"."agents" FOR DELETE TO "authenticated" USING (true);



CREATE POLICY "Auth users delete beds" ON "public"."beds" FOR DELETE USING (true);



CREATE POLICY "Auth users delete bookings" ON "public"."bookings" FOR DELETE USING (true);



CREATE POLICY "Auth users delete conversations" ON "public"."conversations" FOR DELETE TO "authenticated" USING (true);



CREATE POLICY "Auth users delete owners" ON "public"."owners" FOR DELETE USING (true);



CREATE POLICY "Auth users delete rooms" ON "public"."rooms" FOR DELETE USING (true);



CREATE POLICY "Auth users delete soft_locks" ON "public"."soft_locks" FOR DELETE USING (true);



CREATE POLICY "Auth users delete templates" ON "public"."message_templates" FOR DELETE TO "authenticated" USING (true);



CREATE POLICY "Auth users delete visits" ON "public"."visits" FOR DELETE TO "authenticated" USING (true);



CREATE POLICY "Auth users insert activity_log" ON "public"."activity_log" FOR INSERT TO "authenticated" WITH CHECK (true);



CREATE POLICY "Auth users insert bookings" ON "public"."bookings" FOR INSERT WITH CHECK (true);



CREATE POLICY "Auth users insert templates" ON "public"."message_templates" FOR INSERT TO "authenticated" WITH CHECK (true);



CREATE POLICY "Auth users manage agents" ON "public"."agents" FOR INSERT TO "authenticated" WITH CHECK (true);



CREATE POLICY "Auth users manage bed_status_log" ON "public"."bed_status_log" FOR INSERT WITH CHECK (true);



CREATE POLICY "Auth users manage beds" ON "public"."beds" FOR INSERT WITH CHECK (true);



CREATE POLICY "Auth users manage conversations" ON "public"."conversations" FOR INSERT TO "authenticated" WITH CHECK (true);



CREATE POLICY "Auth users manage owners" ON "public"."owners" FOR INSERT WITH CHECK (true);



CREATE POLICY "Auth users manage reminders" ON "public"."follow_up_reminders" FOR INSERT TO "authenticated" WITH CHECK (true);



CREATE POLICY "Auth users manage room_status_log" ON "public"."room_status_log" FOR INSERT WITH CHECK (true);



CREATE POLICY "Auth users manage rooms" ON "public"."rooms" FOR INSERT WITH CHECK (true);



CREATE POLICY "Auth users manage soft_locks" ON "public"."soft_locks" FOR INSERT WITH CHECK (true);



CREATE POLICY "Auth users manage visits" ON "public"."visits" FOR INSERT TO "authenticated" WITH CHECK (true);



CREATE POLICY "Auth users read activity_log" ON "public"."activity_log" FOR SELECT TO "authenticated" USING (true);



CREATE POLICY "Auth users read agents" ON "public"."agents" FOR SELECT TO "authenticated" USING (true);



CREATE POLICY "Auth users read conversations" ON "public"."conversations" FOR SELECT TO "authenticated" USING (true);



CREATE POLICY "Auth users read reminders" ON "public"."follow_up_reminders" FOR SELECT TO "authenticated" USING (true);



CREATE POLICY "Auth users read templates" ON "public"."message_templates" FOR SELECT TO "authenticated" USING (true);



CREATE POLICY "Auth users read visits" ON "public"."visits" FOR SELECT TO "authenticated" USING (true);



CREATE POLICY "Auth users update agents" ON "public"."agents" FOR UPDATE TO "authenticated" USING (true) WITH CHECK (true);



CREATE POLICY "Auth users update beds" ON "public"."beds" FOR UPDATE USING (true) WITH CHECK (true);



CREATE POLICY "Auth users update bookings" ON "public"."bookings" FOR UPDATE USING (true) WITH CHECK (true);



CREATE POLICY "Auth users update conversations" ON "public"."conversations" FOR UPDATE TO "authenticated" USING (true) WITH CHECK (true);



CREATE POLICY "Auth users update owners" ON "public"."owners" FOR UPDATE USING (true) WITH CHECK (true);



CREATE POLICY "Auth users update reminders" ON "public"."follow_up_reminders" FOR UPDATE TO "authenticated" USING (true) WITH CHECK (true);



CREATE POLICY "Auth users update rooms" ON "public"."rooms" FOR UPDATE USING (true) WITH CHECK (true);



CREATE POLICY "Auth users update soft_locks" ON "public"."soft_locks" FOR UPDATE USING (true) WITH CHECK (true);



CREATE POLICY "Auth users update templates" ON "public"."message_templates" FOR UPDATE TO "authenticated" USING (true) WITH CHECK (true);



CREATE POLICY "Auth users update visits" ON "public"."visits" FOR UPDATE TO "authenticated" USING (true) WITH CHECK (true);



CREATE POLICY "System insert notifications" ON "public"."notifications" FOR INSERT TO "authenticated" WITH CHECK (true);



CREATE POLICY "Users can insert own profile" ON "public"."profiles" FOR INSERT TO "authenticated" WITH CHECK (("auth"."uid"() = "id"));



CREATE POLICY "Users can read own profile" ON "public"."profiles" FOR SELECT TO "authenticated" USING (("auth"."uid"() = "id"));



CREATE POLICY "Users can read own roles" ON "public"."user_roles" FOR SELECT TO "authenticated" USING (("user_id" = "auth"."uid"()));



CREATE POLICY "Users can update own profile" ON "public"."profiles" FOR UPDATE TO "authenticated" USING (("auth"."uid"() = "id")) WITH CHECK (("auth"."uid"() = "id"));



CREATE POLICY "Users can view their own roles" ON "public"."user_roles" FOR SELECT TO "authenticated" USING (true);



CREATE POLICY "Users read own notifications" ON "public"."notifications" FOR SELECT TO "authenticated" USING (("user_id" = "auth"."uid"()));



CREATE POLICY "Users update own notifications" ON "public"."notifications" FOR UPDATE TO "authenticated" USING (("user_id" = "auth"."uid"())) WITH CHECK (("user_id" = "auth"."uid"()));



ALTER TABLE "public"."activity_log" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "admins and managers manage properties" ON "public"."properties" TO "authenticated" USING (("public"."has_role"('admin'::"public"."app_role") OR "public"."has_role"('manager'::"public"."app_role")));



ALTER TABLE "public"."agents" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "agents manage leads" ON "public"."leads" TO "authenticated" USING (("public"."has_role"('admin'::"public"."app_role") OR "public"."has_role"('manager'::"public"."app_role") OR "public"."has_role"('agent'::"public"."app_role")));



CREATE POLICY "agents view properties" ON "public"."properties" FOR SELECT TO "authenticated" USING ("public"."has_role"('agent'::"public"."app_role"));



ALTER TABLE "public"."bed_status_log" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."beds" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."bookings" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."conversations" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."escalations" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."follow_up_reminders" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."handoffs" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."landmarks" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."leads" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."message_templates" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."notifications" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."owners" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "owners view own properties" ON "public"."properties" FOR SELECT TO "authenticated" USING (((("owner_id" = "auth"."uid"()) AND "public"."has_role"('owner'::"public"."app_role")) OR ("public"."has_role"('admin'::"public"."app_role") OR "public"."has_role"('manager'::"public"."app_role") OR "public"."has_role"('agent'::"public"."app_role"))));



ALTER TABLE "public"."profiles" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."properties" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."reservations" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."room_status_log" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."rooms" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."soft_locks" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."team_queues" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."visits" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."zones" ENABLE ROW LEVEL SECURITY;




ALTER PUBLICATION "supabase_realtime" OWNER TO "postgres";






ALTER PUBLICATION "supabase_realtime" ADD TABLE ONLY "public"."activity_log";



ALTER PUBLICATION "supabase_realtime" ADD TABLE ONLY "public"."beds";



ALTER PUBLICATION "supabase_realtime" ADD TABLE ONLY "public"."bookings";



ALTER PUBLICATION "supabase_realtime" ADD TABLE ONLY "public"."conversations";



ALTER PUBLICATION "supabase_realtime" ADD TABLE ONLY "public"."escalations";



ALTER PUBLICATION "supabase_realtime" ADD TABLE ONLY "public"."follow_up_reminders";



ALTER PUBLICATION "supabase_realtime" ADD TABLE ONLY "public"."handoffs";



ALTER PUBLICATION "supabase_realtime" ADD TABLE ONLY "public"."notifications";



ALTER PUBLICATION "supabase_realtime" ADD TABLE ONLY "public"."reservations";



ALTER PUBLICATION "supabase_realtime" ADD TABLE ONLY "public"."rooms";



ALTER PUBLICATION "supabase_realtime" ADD TABLE ONLY "public"."soft_locks";



ALTER PUBLICATION "supabase_realtime" ADD TABLE ONLY "public"."zones";



GRANT USAGE ON SCHEMA "public" TO "postgres";
GRANT USAGE ON SCHEMA "public" TO "anon";
GRANT USAGE ON SCHEMA "public" TO "authenticated";
GRANT USAGE ON SCHEMA "public" TO "service_role";



GRANT ALL ON TYPE "public"."app_role" TO "authenticated";
GRANT ALL ON TYPE "public"."app_role" TO "anon";
GRANT ALL ON TYPE "public"."app_role" TO "service_role";

























































































































































GRANT ALL ON FUNCTION "public"."auto_create_beds"() TO "anon";
GRANT ALL ON FUNCTION "public"."auto_create_beds"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."auto_create_beds"() TO "service_role";



GRANT ALL ON FUNCTION "public"."auto_lock_stale_rooms"() TO "anon";
GRANT ALL ON FUNCTION "public"."auto_lock_stale_rooms"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."auto_lock_stale_rooms"() TO "service_role";



GRANT ALL ON FUNCTION "public"."auto_score_lead"() TO "anon";
GRANT ALL ON FUNCTION "public"."auto_score_lead"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."auto_score_lead"() TO "service_role";



GRANT ALL ON FUNCTION "public"."calculate_lead_score"("p_lead_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."calculate_lead_score"("p_lead_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."calculate_lead_score"("p_lead_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."confirm_reservation"("p_reservation_id" "uuid", "p_payment_reference" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."confirm_reservation"("p_reservation_id" "uuid", "p_payment_reference" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."confirm_reservation"("p_reservation_id" "uuid", "p_payment_reference" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."create_overdue_notifications"() TO "anon";
GRANT ALL ON FUNCTION "public"."create_overdue_notifications"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."create_overdue_notifications"() TO "service_role";



GRANT ALL ON FUNCTION "public"."create_reservation_lock"("p_property_id" "uuid", "p_bed_id" "uuid", "p_room_id" "uuid", "p_customer_name" "text", "p_customer_phone" "text", "p_customer_email" "text", "p_move_in_date" "date", "p_room_type" "text", "p_monthly_rent" numeric) TO "anon";
GRANT ALL ON FUNCTION "public"."create_reservation_lock"("p_property_id" "uuid", "p_bed_id" "uuid", "p_room_id" "uuid", "p_customer_name" "text", "p_customer_phone" "text", "p_customer_email" "text", "p_move_in_date" "date", "p_room_type" "text", "p_monthly_rent" numeric) TO "authenticated";
GRANT ALL ON FUNCTION "public"."create_reservation_lock"("p_property_id" "uuid", "p_bed_id" "uuid", "p_room_id" "uuid", "p_customer_name" "text", "p_customer_phone" "text", "p_customer_email" "text", "p_move_in_date" "date", "p_room_type" "text", "p_monthly_rent" numeric) TO "service_role";



GRANT ALL ON FUNCTION "public"."get_property_effort"("p_property_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_property_effort"("p_property_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_property_effort"("p_property_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."handle_new_user"() TO "anon";
GRANT ALL ON FUNCTION "public"."handle_new_user"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."handle_new_user"() TO "service_role";



GRANT ALL ON FUNCTION "public"."has_role"("_role" "public"."app_role") TO "anon";
GRANT ALL ON FUNCTION "public"."has_role"("_role" "public"."app_role") TO "authenticated";
GRANT ALL ON FUNCTION "public"."has_role"("_role" "public"."app_role") TO "service_role";



GRANT ALL ON FUNCTION "public"."log_bed_status_change"() TO "anon";
GRANT ALL ON FUNCTION "public"."log_bed_status_change"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."log_bed_status_change"() TO "service_role";



GRANT ALL ON FUNCTION "public"."log_lead_agent_change"() TO "anon";
GRANT ALL ON FUNCTION "public"."log_lead_agent_change"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."log_lead_agent_change"() TO "service_role";



GRANT ALL ON FUNCTION "public"."log_lead_status_change"() TO "anon";
GRANT ALL ON FUNCTION "public"."log_lead_status_change"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."log_lead_status_change"() TO "service_role";



GRANT ALL ON FUNCTION "public"."log_visit_change"() TO "anon";
GRANT ALL ON FUNCTION "public"."log_visit_change"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."log_visit_change"() TO "service_role";



GRANT ALL ON FUNCTION "public"."match_beds_for_lead"("p_location" "text", "p_budget" numeric, "p_room_type" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."match_beds_for_lead"("p_location" "text", "p_budget" numeric, "p_room_type" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."match_beds_for_lead"("p_location" "text", "p_budget" numeric, "p_room_type" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."on_booking_cancelled"() TO "anon";
GRANT ALL ON FUNCTION "public"."on_booking_cancelled"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."on_booking_cancelled"() TO "service_role";



GRANT ALL ON FUNCTION "public"."on_booking_confirmed"() TO "anon";
GRANT ALL ON FUNCTION "public"."on_booking_confirmed"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."on_booking_confirmed"() TO "service_role";



GRANT ALL ON FUNCTION "public"."on_room_status_confirm"() TO "anon";
GRANT ALL ON FUNCTION "public"."on_room_status_confirm"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."on_room_status_confirm"() TO "service_role";



GRANT ALL ON FUNCTION "public"."on_visit_booked"() TO "anon";
GRANT ALL ON FUNCTION "public"."on_visit_booked"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."on_visit_booked"() TO "service_role";



GRANT ALL ON FUNCTION "public"."recalculate_all_lead_scores"() TO "anon";
GRANT ALL ON FUNCTION "public"."recalculate_all_lead_scores"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."recalculate_all_lead_scores"() TO "service_role";



GRANT ALL ON FUNCTION "public"."route_lead_to_zone"("p_location" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."route_lead_to_zone"("p_location" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."route_lead_to_zone"("p_location" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."update_updated_at_column"() TO "anon";
GRANT ALL ON FUNCTION "public"."update_updated_at_column"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."update_updated_at_column"() TO "service_role";


















GRANT ALL ON TABLE "public"."activity_log" TO "anon";
GRANT ALL ON TABLE "public"."activity_log" TO "authenticated";
GRANT ALL ON TABLE "public"."activity_log" TO "service_role";



GRANT ALL ON TABLE "public"."agents" TO "anon";
GRANT ALL ON TABLE "public"."agents" TO "authenticated";
GRANT ALL ON TABLE "public"."agents" TO "service_role";



GRANT ALL ON TABLE "public"."bed_status_log" TO "anon";
GRANT ALL ON TABLE "public"."bed_status_log" TO "authenticated";
GRANT ALL ON TABLE "public"."bed_status_log" TO "service_role";



GRANT ALL ON TABLE "public"."beds" TO "anon";
GRANT ALL ON TABLE "public"."beds" TO "authenticated";
GRANT ALL ON TABLE "public"."beds" TO "service_role";



GRANT ALL ON TABLE "public"."bookings" TO "anon";
GRANT ALL ON TABLE "public"."bookings" TO "authenticated";
GRANT ALL ON TABLE "public"."bookings" TO "service_role";



GRANT ALL ON TABLE "public"."conversations" TO "anon";
GRANT ALL ON TABLE "public"."conversations" TO "authenticated";
GRANT ALL ON TABLE "public"."conversations" TO "service_role";



GRANT ALL ON TABLE "public"."escalations" TO "anon";
GRANT ALL ON TABLE "public"."escalations" TO "authenticated";
GRANT ALL ON TABLE "public"."escalations" TO "service_role";



GRANT ALL ON TABLE "public"."follow_up_reminders" TO "anon";
GRANT ALL ON TABLE "public"."follow_up_reminders" TO "authenticated";
GRANT ALL ON TABLE "public"."follow_up_reminders" TO "service_role";



GRANT ALL ON TABLE "public"."handoffs" TO "anon";
GRANT ALL ON TABLE "public"."handoffs" TO "authenticated";
GRANT ALL ON TABLE "public"."handoffs" TO "service_role";



GRANT ALL ON TABLE "public"."landmarks" TO "anon";
GRANT ALL ON TABLE "public"."landmarks" TO "authenticated";
GRANT ALL ON TABLE "public"."landmarks" TO "service_role";



GRANT ALL ON TABLE "public"."leads" TO "anon";
GRANT ALL ON TABLE "public"."leads" TO "authenticated";
GRANT ALL ON TABLE "public"."leads" TO "service_role";



GRANT ALL ON TABLE "public"."message_templates" TO "anon";
GRANT ALL ON TABLE "public"."message_templates" TO "authenticated";
GRANT ALL ON TABLE "public"."message_templates" TO "service_role";



GRANT ALL ON TABLE "public"."notifications" TO "anon";
GRANT ALL ON TABLE "public"."notifications" TO "authenticated";
GRANT ALL ON TABLE "public"."notifications" TO "service_role";



GRANT ALL ON TABLE "public"."owners" TO "anon";
GRANT ALL ON TABLE "public"."owners" TO "authenticated";
GRANT ALL ON TABLE "public"."owners" TO "service_role";



GRANT ALL ON TABLE "public"."profiles" TO "anon";
GRANT ALL ON TABLE "public"."profiles" TO "authenticated";
GRANT ALL ON TABLE "public"."profiles" TO "service_role";



GRANT ALL ON TABLE "public"."properties" TO "anon";
GRANT ALL ON TABLE "public"."properties" TO "authenticated";
GRANT ALL ON TABLE "public"."properties" TO "service_role";



GRANT ALL ON TABLE "public"."reservations" TO "anon";
GRANT ALL ON TABLE "public"."reservations" TO "authenticated";
GRANT ALL ON TABLE "public"."reservations" TO "service_role";



GRANT ALL ON TABLE "public"."room_status_log" TO "anon";
GRANT ALL ON TABLE "public"."room_status_log" TO "authenticated";
GRANT ALL ON TABLE "public"."room_status_log" TO "service_role";



GRANT ALL ON TABLE "public"."rooms" TO "anon";
GRANT ALL ON TABLE "public"."rooms" TO "authenticated";
GRANT ALL ON TABLE "public"."rooms" TO "service_role";



GRANT ALL ON TABLE "public"."soft_locks" TO "anon";
GRANT ALL ON TABLE "public"."soft_locks" TO "authenticated";
GRANT ALL ON TABLE "public"."soft_locks" TO "service_role";



GRANT ALL ON TABLE "public"."team_queues" TO "anon";
GRANT ALL ON TABLE "public"."team_queues" TO "authenticated";
GRANT ALL ON TABLE "public"."team_queues" TO "service_role";



GRANT ALL ON TABLE "public"."user_roles" TO "anon";
GRANT ALL ON TABLE "public"."user_roles" TO "authenticated";
GRANT ALL ON TABLE "public"."user_roles" TO "service_role";



GRANT ALL ON TABLE "public"."visits" TO "anon";
GRANT ALL ON TABLE "public"."visits" TO "authenticated";
GRANT ALL ON TABLE "public"."visits" TO "service_role";



GRANT ALL ON TABLE "public"."zones" TO "anon";
GRANT ALL ON TABLE "public"."zones" TO "authenticated";
GRANT ALL ON TABLE "public"."zones" TO "service_role";









ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES TO "service_role";






ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS TO "service_role";






ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES TO "service_role";































