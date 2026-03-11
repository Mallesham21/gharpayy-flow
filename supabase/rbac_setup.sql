-- SQL Migration Script for RBAC
-- Run this in your Supabase SQL Editor

-- 1. Create the role enumeration
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'app_role') THEN
        CREATE TYPE public.app_role AS ENUM ('admin', 'manager', 'agent', 'owner');
    END IF;
END $$;

-- 2. Create the user_roles table
CREATE TABLE IF NOT EXISTS public.user_roles (
    user_id uuid REFERENCES auth.users(id) ON DELETE CASCADE,
    role app_role NOT NULL,
    created_at timestamp with time zone DEFAULT now(),
    UNIQUE (user_id, role)
);

-- Enable RLS on user_roles
ALTER TABLE public.user_roles ENABLE ROW LEVEL SECURITY;

-- Allow users to view their own roles
DROP POLICY IF EXISTS "Users can view their own roles" ON public.user_roles;
CREATE POLICY "Users can view their own roles"
ON public.user_roles
FOR SELECT
TO authenticated
USING (auth.uid() = user_id);

-- Allow admins to manage roles
DROP POLICY IF EXISTS "Admins can manage all roles" ON public.user_roles;
CREATE POLICY "Admins can manage all roles"
ON public.user_roles
FOR ALL
TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.user_roles
    WHERE user_id = auth.uid() AND role = 'admin'
  )
);

-- 3. Create a helper function to check roles
CREATE OR REPLACE FUNCTION public.has_role(_role app_role)
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.user_roles
    WHERE user_id = auth.uid()
    AND role = _role
  );
$$;

-- 4. Update RLS policies for existing tables

-- LEADS Table
ALTER TABLE public.leads ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "agents manage leads" ON public.leads;
CREATE POLICY "agents manage leads"
ON public.leads
FOR ALL
TO authenticated
USING (
  has_role('admin')
  OR has_role('manager')
  OR has_role('agent')
);

-- PROPERTIES Table
ALTER TABLE public.properties ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "owners view own properties" ON public.properties;
CREATE POLICY "owners view own properties"
ON public.properties
FOR SELECT
TO authenticated
USING (
  (owner_id = auth.uid() AND has_role('owner'))
  OR (has_role('admin') OR has_role('manager') OR has_role('agent'))
);

-- Add sample roles for testing (Optional: require actual user IDs to work)
-- INSERT INTO public.user_roles (user_id, role) 
-- VALUES ('your-user-uuid', 'admin');
