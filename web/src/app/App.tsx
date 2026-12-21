import { BrowserRouter, Navigate, Route, Routes, useLocation } from "react-router";
import { lazy, Suspense, type ReactNode } from "react";
import { Loading } from "../design/components";
import { useSession } from "../auth/session";
import { Shell } from "./Shell";
const Login = lazy(() => import("../pages/Login").then((m) => ({ default: m.Login })));
const Summits = lazy(() => import("../pages/Summits").then((m) => ({ default: m.Summits })));
const AddRoutes = lazy(() => import("../pages/AddRoutes").then((m) => ({ default: m.AddRoutes })));
const ActivityDetailPage = lazy(() => import("../pages/ActivityDetail").then((m) => ({ default: m.ActivityDetailPage })));
const PeakDetail = lazy(() => import("../pages/PeakDetail").then((m) => ({ default: m.PeakDetail })));
const Friends = lazy(() => import("../pages/Friends").then((m) => ({ default: m.Friends })));
const GlobePage = lazy(() => import("../pages/Globe").then((m) => ({ default: m.GlobePage })));
const Achievements = lazy(() => import("../pages/Achievements").then((m) => ({ default: m.Achievements })));
const ChallengeDetailPage = lazy(() => import("../pages/ChallengeDetail").then((m) => ({ default: m.ChallengeDetailPage })));
const Profile = lazy(() => import("../pages/Profile").then((m) => ({ default: m.Profile })));
const UserProfilePage = lazy(() => import("../pages/UserProfile").then((m) => ({ default: m.UserProfilePage })));
const Notifications = lazy(() => import("../pages/Notifications").then((m) => ({ default: m.Notifications })));
const ReplayPage = lazy(() => import("../pages/Replay").then((m) => ({ default: m.ReplayPage })));
const PlannedReplayPage = lazy(() => import("../pages/Replay").then((m) => ({ default: m.PlannedReplayPage })));
const DesignerPage = lazy(() => import("../pages/Designer").then((m) => ({ default: m.DesignerPage })));
const PlannedRoutePage = lazy(() => import("../pages/PlannedRoute").then((m) => ({ default: m.PlannedRoutePage })));
const SettingsPage = lazy(() => import("../pages/Settings").then((m) => ({ default: m.SettingsPage })));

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
      <Suspense fallback={<Loading />}>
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
          <Route path="/actividad/:id/vuelo" element={<ReplayPage />} />
          <Route path="/ruta/:id" element={<PlannedRoutePage />} />
          <Route path="/disenar" element={<DesignerPage />} />
          <Route path="/disenar/:routeId" element={<DesignerPage />} />
          <Route path="/ruta/:id/vuelo" element={<PlannedReplayPage />} />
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
      </Suspense>
    </BrowserRouter>
  );
}
