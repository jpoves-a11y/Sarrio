import { BrowserRouter, Navigate, Route, Routes, useLocation } from "react-router";
import type { ReactNode } from "react";
import { useSession } from "../auth/session";
import { Shell } from "./Shell";
import { Login } from "../pages/Login";
import { Summits } from "../pages/Summits";
import { AddRoutes } from "../pages/AddRoutes";
import { ActivityDetailPage } from "../pages/ActivityDetail";
import { PeakDetail } from "../pages/PeakDetail";
import { Friends } from "../pages/Friends";
import { GlobePage } from "../pages/Globe";
import { Achievements } from "../pages/Achievements";
import { ChallengeDetailPage } from "../pages/ChallengeDetail";
import { Profile } from "../pages/Profile";
import { UserProfilePage } from "../pages/UserProfile";
import { Notifications } from "../pages/Notifications";
import { SettingsPage } from "../pages/Settings";

function RequireSession({ children }: { children: ReactNode }) {
  const { token } = useSession();
  const location = useLocation();
  if (!token) return <Navigate to="/entrar" replace state={{ from: location.pathname }} />;
  return children;
}

export function App() {
  const { token } = useSession();
  return (
    <BrowserRouter>
      <Routes>
        <Route path="/entrar" element={token ? <Navigate to="/cumbres" replace /> : <Login />} />
        <Route
          element={
            <RequireSession>
              <Shell />
            </RequireSession>
          }
        >
          <Route path="/" element={<Navigate to="/cumbres" replace />} />
          <Route path="/cumbres" element={<Summits />} />
          <Route path="/pico/:peakId" element={<PeakDetail />} />
          <Route path="/actividad/:id" element={<ActivityDetailPage />} />
          <Route path="/anadir" element={<AddRoutes />} />
          <Route path="/amigos" element={<Friends />} />
          <Route path="/globo" element={<GlobePage />} />
          <Route path="/logros" element={<Achievements />} />
          <Route path="/logros/retos/:id" element={<ChallengeDetailPage />} />
          <Route path="/perfil" element={<Profile />} />
          <Route path="/u/:username" element={<UserProfilePage />} />
          <Route path="/notificaciones" element={<Notifications />} />
          <Route path="/ajustes" element={<SettingsPage />} />
          <Route path="*" element={<Navigate to="/cumbres" replace />} />
        </Route>
      </Routes>
    </BrowserRouter>
  );
}
