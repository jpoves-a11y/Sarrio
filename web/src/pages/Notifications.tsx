import { useEffect } from "react";
import { Link } from "react-router";
import { Bell } from "lucide-react";
import { api } from "../api/api";
import type { AppNotification } from "../api/types";
import { Avatar, EmptyState, ErrorBox, Loading, PageHead, stagger } from "../design/components";
import { fmtRelative } from "../lib/format";
import { useAsync } from "../lib/useAsync";
import { refreshCounts } from "../app/Shell";

/** El texto de un aviso (como `AppNotification.text` en la app). */
function text(n: AppNotification): string {
  const what = n.label ? `«${n.label}»` : "tu salida";
  switch (n.kind) {
    case "friend_request": return "quiere ser tu amigo";
    case "friend_accepted": return "ha aceptado tu solicitud";
    case "like": return `le ha gustado ${what}`;
    case "comment": return `ha comentado ${what}`;
    case "challenge_invite": return "te ha invitado a un reto";
    case "badge": return "ha conseguido un emblema";
    default: return "tiene algo para ti";
  }
}

function target(n: AppNotification): string {
  if (n.kind === "friend_request" || n.kind === "friend_accepted") return n.actor ? `/u/${n.actor.username}` : "/amigos";
  if (n.kind === "challenge_invite" && n.targetId) return `/logros/retos/${n.targetId}`;
  return "/amigos";
}

export function Notifications() {
  const list = useAsync(() => api.notifications(), []);
  // Abrirlos los marca como leídos
  useEffect(() => {
    if (list.data?.unread) void api.markNotificationsRead().then(refreshCounts, () => undefined);
  }, [list.data]);

  return (
    <div className="page narrow">
      <PageHead title="Avisos" />
      {list.loading && !list.data ? (
        <Loading />
      ) : list.error ? (
        <ErrorBox error={list.error} retry={list.reload} />
      ) : list.data!.notifications.length === 0 ? (
        <EmptyState icon={Bell} title="Nada nuevo" message="Aquí verás las solicitudes de amistad, los me gusta y los comentarios." />
      ) : (
        <div className="list">
          {list.data!.notifications.map((n, i) => (
            <Link key={n.id} to={target(n)} className={`row-item link appear ${n.read ? "" : "unread"}`} style={stagger(i)}>
              <Avatar user={n.actor} size={40} />
              <div className="grow">
                <span>
                  <b>{n.actor?.displayName ?? "Alguien"}</b> {text(n)}
                </span>
                <div className="meta">{fmtRelative(n.createdAt)}</div>
              </div>
              {!n.read && <span className="unread-dot" aria-label="Sin leer" />}
            </Link>
          ))}
        </div>
      )}
    </div>
  );
}
