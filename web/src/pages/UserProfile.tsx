import { useMemo, useState } from "react";
import { Link, useNavigate, useParams } from "react-router";
import { Ban, Flag, MountainSnow, UserCheck, UserPlus } from "lucide-react";
import { api } from "../api/api";
import type { FriendStatus } from "../api/types";
import { useSession } from "../auth/session";
import { Avatar, Dialog, ErrorBox, Loading, SectionHeader, StatRow, stagger, useToast } from "../design/components";
import { fmtDateShort, fmtInt, fmtMeters } from "../lib/format";
import { useAsync } from "../lib/useAsync";
import { BadgeMedal } from "./badges";
import { peakEntries } from "./Summits";

const REASONS = ["Spam", "Contenido ofensivo", "Suplantación", "Otro motivo"];

/** El perfil de otra persona: sus cifras, sus cimas y sus emblemas (si sois amigos). */
export function UserProfilePage() {
  const { username = "" } = useParams();
  const { me } = useSession();
  const navigate = useNavigate();
  const profile = useAsync(() => api.user(username), [username]);
  const [dialog, setDialog] = useState<"unfriend" | "block" | "report" | null>(null);
  const [toast, showToast] = useToast();
  const peaks = useMemo(() => peakEntries(profile.data?.ascents ?? []).sort((a, b) => (b.peak.ele ?? 0) - (a.peak.ele ?? 0)), [profile.data]);

  if (me && username === me.username) {
    navigate("/perfil", { replace: true });
    return null;
  }
  if (profile.loading && !profile.data) return <Loading />;
  if (profile.error) return <div className="page"><ErrorBox error={profile.error} retry={profile.reload} /></div>;
  const p = profile.data!;
  const setStatus = (friendStatus: FriendStatus) => profile.setData({ ...p, friendStatus });

  return (
    <div className="page">
      <header className="profile-head appear">
        <Avatar user={p} size={84} />
        <div className="grow">
          <h1>{p.displayName}</h1>
          <div className="muted">
            @{p.username}
            {p.city ? ` · ${p.city}` : ""}
          </div>
          {p.bio && <p style={{ marginTop: 6 }}>{p.bio}</p>}
        </div>
        <div style={{ display: "flex", gap: 8, flexWrap: "wrap", justifyContent: "flex-end" }}>
          {p.friendStatus === "none" && (
            <button className="btn primary small" onClick={async () => setStatus(await api.sendFriendRequest(p.id))}>
              <UserPlus size={15} /> Añadir
            </button>
          )}
          {p.friendStatus === "incoming" && (
            <button className="btn primary small" onClick={async () => setStatus(await api.acceptFriend(p.id))}>
              <UserCheck size={15} /> Aceptar
            </button>
          )}
          {p.friendStatus === "outgoing" && (
            <button className="btn secondary small" onClick={async () => { await api.removeFriend(p.id); setStatus("none"); }}>
              Solicitud enviada · cancelar
            </button>
          )}
          {p.friendStatus === "friends" && (
            <button className="btn secondary small" onClick={() => setDialog("unfriend")}>
              <UserCheck size={15} /> Amigos
            </button>
          )}
          {p.friendStatus !== "blocked" && (
            <button className="btn ghost small" onClick={() => setDialog("block")} aria-label="Bloquear">
              <Ban size={15} />
            </button>
          )}
          <button className="btn ghost small" onClick={() => setDialog("report")} aria-label="Reportar">
            <Flag size={15} />
          </button>
        </div>
      </header>

      <div className="card boxed appear" style={stagger(1)}>
        <StatRow
          stats={[
            { label: "Picos", value: fmtInt(p.summary.uniquePeaks) },
            { label: "Ascensiones", value: fmtInt(p.summary.ascents) },
            { label: "Cima más alta", value: p.summary.highestPeak?.ele != null ? fmtMeters(p.summary.highestPeak.ele) : "—", unit: p.summary.highestPeak?.ele != null ? "m" : undefined },
          ]}
        />
      </div>

      {p.friendStatus !== "friends" && peaks.length === 0 && (
        <p className="muted" style={{ marginTop: 24 }}>Cuando seáis amigos verás sus cimas y emblemas.</p>
      )}

      {p.badges.length > 0 && (
        <>
          <SectionHeader title="Emblemas" />
          <div className="badge-row">
            {p.badges.map((b) => (
              <div key={b.id} className="badge-mini" title={b.description}>
                <BadgeMedal badge={b} size={64} earned />
                <span>{b.name}</span>
              </div>
            ))}
          </div>
        </>
      )}

      {peaks.length > 0 && (
        <>
          <SectionHeader title="Sus cimas" />
          <div className="grid auto">
            {peaks.map((e, i) => (
              <Link key={e.peak.id} to={`/pico/${e.peak.id}`} state={{ peak: e.peak }} className="peak-card pressable appear" style={stagger(i)}>
                <div className="peak-card-top">
                  <MountainSnow size={18} strokeWidth={1.4} className="accent" />
                  {e.ascents.length > 1 && <span className="chip accent num">×{e.ascents.length}</span>}
                </div>
                <div className="peak-name">{e.peak.nameEs ?? e.peak.name}</div>
                <div className="peak-ele num">{e.peak.ele != null ? `${fmtMeters(e.peak.ele)} m` : "—"}</div>
                <div className="muted" style={{ fontSize: 12 }}>{fmtDateShort(e.last)}</div>
              </Link>
            ))}
          </div>
        </>
      )}

      {dialog === "unfriend" && (
        <Dialog title={`¿Dejar de ser amigo de ${p.displayName}?`} onClose={() => setDialog(null)}>
          <p className="muted">Dejaréis de ver vuestras salidas en Amigos.</p>
          <div className="actions">
            <button className="btn secondary" onClick={() => setDialog(null)}>Cancelar</button>
            <button className="btn primary" onClick={async () => { await api.removeFriend(p.id); setDialog(null); profile.reload(); }}>
              Dejar de ser amigos
            </button>
          </div>
        </Dialog>
      )}
      {dialog === "block" && (
        <Dialog title={`¿Bloquear a ${p.displayName}?`} onClose={() => setDialog(null)}>
          <p className="muted">Dejaréis de ser amigos y no os veréis en Sarrio.</p>
          <div className="actions">
            <button className="btn secondary" onClick={() => setDialog(null)}>Cancelar</button>
            <button className="btn primary" style={{ background: "var(--danger)", boxShadow: "none" }} onClick={async () => { await api.block(p.id); setDialog(null); navigate("/amigos"); }}>
              Bloquear
            </button>
          </div>
        </Dialog>
      )}
      {dialog === "report" && (
        <Dialog title="¿Qué pasa?" onClose={() => setDialog(null)}>
          <div className="list">
            {REASONS.map((reason) => (
              <button
                key={reason}
                className="row-item link"
                style={{ border: 0, background: "none", width: "100%", textAlign: "left" }}
                onClick={async () => {
                  await api.report("user", p.id, reason).catch(() => undefined);
                  setDialog(null);
                  showToast("Gracias. Lo revisaremos.");
                }}
              >
                {reason}
              </button>
            ))}
          </div>
        </Dialog>
      )}
      {toast}
    </div>
  );
}
