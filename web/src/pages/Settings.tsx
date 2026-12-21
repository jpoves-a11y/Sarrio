import { useEffect, useRef, useState } from "react";
import { useNavigate } from "react-router";
import { Camera, LogOut, MapPin, Trash2 } from "lucide-react";
import { api } from "../api/api";
import type { PrivacyZone, Visibility } from "../api/types";
import { session, useSession } from "../auth/session";
import { Avatar, Dialog, ErrorBox, PageHead, SectionHeader, Segmented, useToast } from "../design/components";
import { useAsync } from "../lib/useAsync";
import { ACCENT, mapboxgl } from "../map/mapbox";
import { TerrainMap } from "../map/TerrainMap";
import { VISIBILITY } from "./ActivityDetail";

/** Ajustes de la cuenta: perfil y foto, privacidad, bloqueados, cerrar sesión y borrar la cuenta. */
export function SettingsPage() {
  const [toast, showToast] = useToast();
  return (
    <div className="page narrow">
      <PageHead title="Ajustes" />
      <ProfileSection onSaved={() => showToast("Perfil guardado")} />
      <PrivacySection onSaved={showToast} />
      <BlockedSection />
      <AccountSection />
      {toast}
    </div>
  );
}

/** JPEG cuadrado de 512 px recortado al centro (como el recorte de la app), por debajo de 300 KB. */
async function squareJPEG(file: File): Promise<Blob> {
  const bitmap = await createImageBitmap(file);
  const side = Math.min(bitmap.width, bitmap.height);
  const canvas = document.createElement("canvas");
  canvas.width = canvas.height = 512;
  const ctx = canvas.getContext("2d")!;
  ctx.drawImage(bitmap, (bitmap.width - side) / 2, (bitmap.height - side) / 2, side, side, 0, 0, 512, 512);
  for (const q of [0.86, 0.75, 0.6]) {
    const blob = await new Promise<Blob | null>((r) => canvas.toBlob(r, "image/jpeg", q));
    if (blob && blob.size <= 290 * 1024) return blob;
  }
  throw new Error("La foto es demasiado grande.");
}

function ProfileSection({ onSaved }: { onSaved: () => void }) {
  const { me } = useSession();
  const [displayName, setDisplayName] = useState(me?.displayName ?? "");
  const [city, setCity] = useState(me?.city ?? "");
  const [bio, setBio] = useState(me?.bio ?? "");
  const [error, setError] = useState<Error | null>(null);
  const [saving, setSaving] = useState(false);
  const fileInput = useRef<HTMLInputElement>(null);
  if (!me) return null;
  const dirty = displayName !== me.displayName || city !== (me.city ?? "") || bio !== (me.bio ?? "");

  const save = async () => {
    setSaving(true);
    setError(null);
    try {
      session.updateMe(await api.updateMe({ displayName: displayName.trim(), city: city.trim(), bio: bio.trim() }));
      onSaved();
    } catch (e) {
      setError(e as Error);
    } finally {
      setSaving(false);
    }
  };

  const upload = async (file: File | undefined) => {
    if (!file) return;
    setError(null);
    try {
      const { avatarKey } = await api.uploadAvatar(await squareJPEG(file));
      session.updateMe({ ...me, avatarKey });
    } catch (e) {
      setError(e as Error);
    }
  };

  return (
    <section>
      <SectionHeader title="Perfil" />
      <div className="settings-profile">
        <div className="avatar-edit">
          <Avatar user={me} size={96} />
          <button className="btn secondary small" onClick={() => fileInput.current?.click()}>
            <Camera size={15} /> Cambiar foto
          </button>
          {me.avatarKey && (
            <button
              className="btn ghost small"
              onClick={async () => {
                await api.deleteAvatar();
                session.updateMe({ ...me, avatarKey: null });
              }}
            >
              Quitar
            </button>
          )}
          <input ref={fileInput} type="file" accept="image/*" hidden onChange={(e) => upload(e.target.files?.[0])} />
        </div>
        <div className="form" style={{ flex: 1 }}>
          <div className="field">
            <label htmlFor="dn">Nombre</label>
            <input id="dn" className="input" maxLength={60} value={displayName} onChange={(e) => setDisplayName(e.target.value)} />
          </div>
          <div className="field">
            <label>Usuario</label>
            <div className="muted">@{me.username} · no se puede cambiar</div>
          </div>
          <div className="field">
            <label htmlFor="city">Ciudad</label>
            <input id="city" className="input" maxLength={60} value={city} onChange={(e) => setCity(e.target.value)} placeholder="Jaca, Huesca" />
          </div>
          <div className="field">
            <label htmlFor="bio">Bio</label>
            <textarea id="bio" className="textarea" maxLength={280} value={bio} onChange={(e) => setBio(e.target.value)} />
          </div>
          {error && <ErrorBox error={error} />}
          <div>
            <button className="btn primary" disabled={!dirty || saving} onClick={save}>
              Guardar
            </button>
          </div>
        </div>
      </div>
    </section>
  );
}

/** Un círculo como polígono (para pintar las zonas de privacidad). */
function circle(lat: number, lon: number, radiusM: number): GeoJSON.Feature {
  const pts: number[][] = [];
  for (let i = 0; i <= 64; i++) {
    const a = (i / 64) * 2 * Math.PI;
    pts.push([lon + ((radiusM / 111_320) * Math.sin(a)) / Math.cos((lat * Math.PI) / 180), lat + (radiusM / 110_540) * Math.cos(a)]);
  }
  return { type: "Feature", properties: {}, geometry: { type: "Polygon", coordinates: [pts] } };
}

function PrivacySection({ onSaved }: { onSaved: (t: string) => void }) {
  const { me } = useSession();
  const zones = useAsync(() => api.privacyZones(), []);
  const [pending, setPending] = useState<{ lat: number; lon: number } | null>(null);
  const [radius, setRadius] = useState("500");
  const [error, setError] = useState<Error | null>(null);
  const mapRef = useRef<mapboxgl.Map | null>(null);

  // Redibujar las zonas cuando cambian
  useEffect(() => {
    const map = mapRef.current;
    if (!map) return;
    const features = [...(zones.data ?? []).map((z) => circle(z.lat, z.lon, z.radiusM))];
    (map.getSource("zones") as mapboxgl.GeoJSONSource | undefined)?.setData({ type: "FeatureCollection", features });
    (map.getSource("pending") as mapboxgl.GeoJSONSource | undefined)?.setData({
      type: "FeatureCollection",
      features: pending ? [circle(pending.lat, pending.lon, Number(radius))] : [],
    });
  }, [zones.data, pending, radius]);

  if (!me) return null;
  const add = async () => {
    if (!pending) return;
    setError(null);
    try {
      const z = await api.addPrivacyZone(pending.lat, pending.lon, Number(radius));
      zones.setData((l) => [...(l ?? []), z]);
      setPending(null);
      onSaved("Zona añadida");
    } catch (e) {
      setError(e as Error);
    }
  };
  const remove = async (z: PrivacyZone) => {
    await api.deletePrivacyZone(z.id);
    zones.setData((l) => (l ?? []).filter((x) => x.id !== z.id));
  };
  const first = zones.data?.[0];

  return (
    <section>
      <SectionHeader title="Privacidad" />
      <div className="field" style={{ marginBottom: 20 }}>
        <label>Quién ve tus salidas nuevas</label>
        <Segmented
          value={me.defaultVisibility}
          onChange={async (v: Visibility) => {
            session.updateMe(await api.updateMe({ defaultVisibility: v }));
            onSaved("Guardado");
          }}
          options={(Object.keys(VISIBILITY) as Visibility[]).map((v) => ({ value: v, label: VISIBILITY[v].label }))}
        />
      </div>
      <div className="field">
        <label>Zonas privadas</label>
        <p className="muted" style={{ fontSize: 13 }}>
          Tus rutas se recortan dentro de estas zonas (tu casa, tu trabajo) antes de enseñarlas a otros. Toca el mapa para añadir una.
        </p>
      </div>
      <TerrainMap
        className="rounded"
        style={{ height: 340, margin: "12px 0" }}
        pitch={0}
        bearing={0}
        zoom={first ? 13 : 5.2}
        center={first ? [first.lon, first.lat] : [-3.7, 40.4]}
        look={{ exaggeration: 1 }}
        onReady={(map) => {
          mapRef.current = map;
          map.addSource("zones", { type: "geojson", data: { type: "FeatureCollection", features: (zones.data ?? []).map((z) => circle(z.lat, z.lon, z.radiusM)) } });
          map.addSource("pending", { type: "geojson", data: { type: "FeatureCollection", features: [] } });
          map.addLayer({ id: "zones-fill", type: "fill", source: "zones", paint: { "fill-color": ACCENT, "fill-opacity": 0.28, "fill-emissive-strength": 1 } });
          map.addLayer({ id: "zones-line", type: "line", source: "zones", paint: { "line-color": ACCENT, "line-width": 2, "line-emissive-strength": 1 } });
          map.addLayer({ id: "pending-fill", type: "fill", source: "pending", paint: { "fill-color": "#ffffff", "fill-opacity": 0.25, "fill-emissive-strength": 1 } });
          map.addLayer({ id: "pending-line", type: "line", source: "pending", paint: { "line-color": "#ffffff", "line-width": 2, "line-dasharray": [2, 2], "line-emissive-strength": 1 } });
          map.on("click", (e) => setPending({ lat: e.lngLat.lat, lon: e.lngLat.lng }));
        }}
      />
      {pending && (
        <div className="zone-add appear">
          <MapPin size={16} className="accent" />
          <span>Radio</span>
          <select className="select" style={{ width: "auto" }} value={radius} onChange={(e) => setRadius(e.target.value)}>
            {["200", "500", "1000", "2000"].map((r) => (
              <option key={r} value={r}>
                {r === "1000" ? "1 km" : r === "2000" ? "2 km" : `${r} m`}
              </option>
            ))}
          </select>
          <button className="btn primary small" onClick={add}>
            Añadir zona
          </button>
          <button className="btn ghost small" onClick={() => setPending(null)}>
            Cancelar
          </button>
        </div>
      )}
      {error && <ErrorBox error={error} />}
      <div className="list">
        {(zones.data ?? []).map((z, i) => (
          <div key={z.id} className="row-item">
            <MapPin size={16} className="accent" />
            <div className="grow">
              <div className="title" style={{ fontSize: 14 }}>Zona {i + 1}</div>
              <div className="meta num">
                {z.lat.toFixed(4)}, {z.lon.toFixed(4)} · {z.radiusM >= 1000 ? `${z.radiusM / 1000} km` : `${z.radiusM} m`}
              </div>
            </div>
            <button
              className="btn ghost small"
              onClick={() => {
                mapRef.current?.flyTo({ center: [z.lon, z.lat], zoom: 13 });
              }}
            >
              Ver
            </button>
            <button className="btn danger small" onClick={() => remove(z)} aria-label="Quitar zona">
              <Trash2 size={15} />
            </button>
          </div>
        ))}
      </div>
    </section>
  );
}

function BlockedSection() {
  const blocked = useAsync(() => api.blocked(), []);
  if (!blocked.data?.length) return null;
  return (
    <section>
      <SectionHeader title="Bloqueados" />
      <div className="list">
        {blocked.data.map((u) => (
          <div key={u.id} className="row-item">
            <Avatar user={u} size={32} />
            <div className="grow">
              <div className="title" style={{ fontSize: 14 }}>{u.displayName}</div>
              <div className="meta">@{u.username}</div>
            </div>
            <button
              className="btn ghost small"
              onClick={async () => {
                await api.unblock(u.id);
                blocked.setData((l) => (l ?? []).filter((x) => x.id !== u.id));
              }}
            >
              Desbloquear
            </button>
          </div>
        ))}
      </div>
    </section>
  );
}

function AccountSection() {
  const navigate = useNavigate();
  const [confirm, setConfirm] = useState(false);
  const [error, setError] = useState<Error | null>(null);
  return (
    <section>
      <SectionHeader title="Cuenta" />
      <div className="row-item">
        <div className="grow">
          <div className="title" style={{ fontSize: 14 }}>Cerrar sesión en este ordenador</div>
          <div className="meta">Para volver a entrar, escanea otra vez el código con el iPhone.</div>
        </div>
        <button
          className="btn secondary small"
          onClick={() => {
            session.signOut();
            navigate("/entrar");
          }}
        >
          <LogOut size={15} /> Cerrar sesión
        </button>
      </div>
      <div className="row-item">
        <div className="grow">
          <div className="title" style={{ fontSize: 14 }}>Eliminar cuenta</div>
          <div className="meta">Se borran tu perfil, tus cumbres y tu actividad social.</div>
        </div>
        <button className="btn danger small" onClick={() => setConfirm(true)}>
          Eliminar
        </button>
      </div>
      {confirm && (
        <Dialog title="¿Eliminar tu cuenta?" onClose={() => setConfirm(false)}>
          <p className="muted">Se borrarán tu perfil, tus cumbres y tu actividad social. No se puede deshacer.</p>
          {error && <ErrorBox error={error} />}
          <div className="actions">
            <button className="btn secondary" onClick={() => setConfirm(false)}>
              Cancelar
            </button>
            <button
              className="btn primary"
              style={{ background: "var(--danger)", boxShadow: "none" }}
              onClick={async () => {
                try {
                  await api.deleteAccount();
                  session.signOut();
                  navigate("/entrar");
                } catch (e) {
                  setError(e as Error);
                }
              }}
            >
              Eliminar definitivamente
            </button>
          </div>
        </Dialog>
      )}
    </section>
  );
}
