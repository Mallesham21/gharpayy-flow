import { createContext, useContext, useEffect, useState, type ReactNode } from 'react';
import { supabase } from '@/integrations/supabase/client';
import type { User, Session } from '@supabase/supabase-js';

export type UserRole = 'admin' | 'manager' | 'agent' | 'owner';

interface AuthContextType {
  user: User | null;
  session: Session | null;
  role: UserRole | null;
  loading: boolean;
  signOut: () => Promise<void>;
  hasRole: (roles: UserRole[]) => boolean;
}

const AuthContext = createContext<AuthContextType>({ 
  user: null, 
  session: null, 
  role: null, 
  loading: true, 
  signOut: async () => {},
  hasRole: () => false
});

export const useAuth = () => useContext(AuthContext);

export const AuthProvider = ({ children }: { children: ReactNode }) => {
  const [user, setUser] = useState<User | null>(null);
  const [session, setSession] = useState<Session | null>(null);
  const [role, setRole] = useState<UserRole | null>(null);
  const [loading, setLoading] = useState(true);

  const fetchUserRole = async (userId: string) => {
    try {
      console.log('Auth: Fetching role for user:', userId);
      
      // We use 'as any' here because the local types.ts doesn't have 'user_roles' yet
      const { data, error } = await (supabase.from('user_roles' as any) as any)
        .select('role')
        .eq('user_id', userId)
        .maybeSingle();
      
      if (error) {
        console.error('Auth: SUPABASE ROLE ERROR:', error);
        return null;
      }
      
      console.log('Auth: Role data received:', data);
      return (data?.role as UserRole) || null;
    } catch (err) {
      console.error('Auth: UNEXPECTED ROLE ERROR:', err);
      return null;
    }
  };

  useEffect(() => {
    const handleAuthStateChange = async (session: Session | null) => {
      setSession(session);
      const currentUser = session?.user ?? null;
      setUser(currentUser);
      
      if (currentUser) {
        setLoading(true);
        const fetchedRole = await fetchUserRole(currentUser.id);
        setRole(fetchedRole);
      } else {
        setRole(null);
      }
      setLoading(false);
    };

    const { data: { subscription } } = supabase.auth.onAuthStateChange((_event, session) => {
      handleAuthStateChange(session);
    });

    supabase.auth.getSession().then(({ data: { session } }) => {
      handleAuthStateChange(session);
    });

    return () => subscription.unsubscribe();
  }, []);

  const signOut = async () => {
    await supabase.auth.signOut();
  };

  const hasRole = (roles: UserRole[]) => {
    if (!role) return false;
    return roles.includes(role);
  };

  return (
    <AuthContext.Provider value={{ user, session, role, loading, signOut, hasRole }}>
      {children}
    </AuthContext.Provider>
  );
};
