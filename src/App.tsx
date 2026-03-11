import { Toaster } from "@/components/ui/toaster";
import { Toaster as Sonner } from "@/components/ui/sonner";
import { TooltipProvider } from "@/components/ui/tooltip";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { BrowserRouter, Routes, Route } from "react-router-dom";
import { AuthProvider } from "@/contexts/AuthContext";
import ProtectedRoute from "@/components/ProtectedRoute";
import Dashboard from "./pages/Dashboard";
import Leads from "./pages/Leads";
import Pipeline from "./pages/Pipeline";
import Visits from "./pages/Visits";
import Conversations from "./pages/Conversations";
import Analytics from "./pages/Analytics";
import Historical from "./pages/Historical";
import SettingsPage from "./pages/SettingsPage";
import LeadCapture from "./pages/LeadCapture";
import Owners from "./pages/Owners";
import Inventory from "./pages/Inventory";
import EffortDashboard from "./pages/EffortDashboard";
import Availability from "./pages/Availability";
import Matching from "./pages/Matching";
import Bookings from "./pages/Bookings";
import ZoneManagement from "./pages/ZoneManagement";
import Explore from "./pages/Explore";
import PropertyDetail from "./pages/PropertyDetail";
import LandingPage from "./pages/LandingPage";
import Auth from "./pages/Auth";
import ResetPassword from "./pages/ResetPassword";
import OwnerPortal from "./pages/OwnerPortal";
import NotFound from "./pages/NotFound";
import BookingConfirmation from "./pages/BookingConfirmation";

const queryClient = new QueryClient();

const App = () => (
  <QueryClientProvider client={queryClient}>
    <AuthProvider>
      <TooltipProvider>
        <Toaster />
        <Sonner />
        <BrowserRouter>
          <Routes>
            {/* Public customer-facing routes */}
            <Route path="/" element={<LandingPage />} />
            <Route path="/explore" element={<Explore />} />
            <Route path="/property/:propertyId" element={<PropertyDetail />} />
            <Route path="/capture" element={<LeadCapture />} />
            <Route path="/auth" element={<Auth />} />
            <Route path="/reset-password" element={<ResetPassword />} />
            <Route path="/booking-confirmation" element={<BookingConfirmation />} />

            {/* Owner-facing portal */}
            <Route path="/owner-portal" element={<ProtectedRoute allowedRoles={['admin', 'owner']}><OwnerPortal /></ProtectedRoute>} />

            {/* Internal CRM routes */}
            <Route path="/dashboard" element={<ProtectedRoute allowedRoles={['admin', 'manager', 'agent']}><Dashboard /></ProtectedRoute>} />
            <Route path="/leads" element={<ProtectedRoute allowedRoles={['admin', 'manager', 'agent']}><Leads /></ProtectedRoute>} />
            <Route path="/pipeline" element={<ProtectedRoute allowedRoles={['admin', 'manager', 'agent']}><Pipeline /></ProtectedRoute>} />
            <Route path="/visits" element={<ProtectedRoute allowedRoles={['admin', 'manager', 'agent']}><Visits /></ProtectedRoute>} />
            <Route path="/conversations" element={<ProtectedRoute allowedRoles={['admin', 'manager', 'agent']}><Conversations /></ProtectedRoute>} />
            <Route path="/analytics" element={<ProtectedRoute allowedRoles={['admin', 'manager']}><Analytics /></ProtectedRoute>} />
            <Route path="/historical" element={<ProtectedRoute allowedRoles={['admin', 'manager']}><Historical /></ProtectedRoute>} />
            <Route path="/settings" element={<ProtectedRoute allowedRoles={['admin', 'manager', 'agent', 'owner']}><SettingsPage /></ProtectedRoute>} />
            <Route path="/owners" element={<ProtectedRoute allowedRoles={['admin', 'manager']}><Owners /></ProtectedRoute>} />
            <Route path="/inventory" element={<ProtectedRoute allowedRoles={['admin', 'manager']}><Inventory /></ProtectedRoute>} />
            <Route path="/effort" element={<ProtectedRoute allowedRoles={['admin', 'manager']}><EffortDashboard /></ProtectedRoute>} />
            <Route path="/availability" element={<ProtectedRoute allowedRoles={['admin', 'manager']}><Availability /></ProtectedRoute>} />
            <Route path="/matching" element={<ProtectedRoute allowedRoles={['admin', 'manager']}><Matching /></ProtectedRoute>} />
            <Route path="/bookings" element={<ProtectedRoute allowedRoles={['admin', 'manager', 'agent']}><Bookings /></ProtectedRoute>} />
            <Route path="/zones" element={<ProtectedRoute allowedRoles={['admin']}><ZoneManagement /></ProtectedRoute>} />
            <Route path="*" element={<NotFound />} />
          </Routes>
        </BrowserRouter>
      </TooltipProvider>
    </AuthProvider>
  </QueryClientProvider>
);

export default App;
