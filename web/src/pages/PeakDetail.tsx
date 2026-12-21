import { Link, useLocation, useNavigate, useParams } from "react-router";
import { ArrowLeft, Flag } from "lucide-react";
import { api } from "../api/api";
import type { PeakRef } from "../api/types";
import { ErrorBox, Loading, SectionHeader, StatRow, stagger } from "../design/components";
import { fmtDate, fmtDateShort, fmtInt, fmtMeters, fmtTime } from "../lib/format";
import { useAsync } from "../lib/useAsync";
import { mapboxgl } from "../map/mapbox";
import { peakMarkerElement } from "../map/RouteMap";
import { TerrainMap } from "../map/TerrainMap";

/** La ficha de un pico: su relieve en 3D y tus ascensiones (como `PeakDetailView`). */
export function PeakDetail() {
  const { peakId = "" } = useParams();
  const id = Number(peakId);
  const location = useLocation();
  const navigate = useNavigate();
  const library = useAsync(() => api.library(), []);
  if (library.loading && !library.data) return <Loading />;
  if (library.error) return <div className="page"><ErrorBox error={library.error} retry={library.reload} /></div>;

  const ascents = library.data!.ascents.filter((a) => a.peak.id === id).sort((a, b) => b.summitedAt - a.summitedAt);
  const peak: PeakRef | undefined = ascents[0]?.peak ?? (location.state as { peak?: PeakRef } | null)?.peak;
  if (!peak) {
    return (
      <div className="page">
        <ErrorBox error={new Error("Aún no has subido este pico.")} />
      </div>
    );
  }
  const first = ascents.at(-1);

  return (
    <div className="page">
      <button className="btn ghost small back" onClick={() => navigate(-1)}>
        <ArrowLeft size={16} /> Volver
      </button>
      <TerrainMap
        key={peak.id}
        className="rounded appear"
        style={{ height: 480 }}
        center={[peak.lon, peak.lat]}
        zoom={13.4}
        pitch={64}
        bearing={-25}
        look={{ exaggeration: 1.4 }}
        onReady={(map) => {
          new mapboxgl.Marker({ element: peakMarkerElement(peak), anchor: "bottom" }).setLngLat([peak.lon, peak.lat]).addTo(map);
          // Una vuelta lenta hasta que se toque el mapa
          let spinning = true;
          const stop = () => (spinning = false);
          map.on("mousedown", stop);
          map.on("wheel", stop);
          let bearing = map.getBearing();
          const spin = () => {
            if (!spinning || !map.getContainer().isConnected) return;
            bearing += 0.04;
            map.setBearing(bearing);
            requestAnimationFrame(spin);
          };
          requestAnimationFrame(spin);
        }}
      />
      <div className="peak-sheet card boxed appear" style={stagger(1)}>
        <div className="eyebrow muted">{peak.range ?? "Cima"}</div>
        <h1>{peak.nameEs ?? peak.name}</h1>
        {peak.nameEs && peak.nameEs !== peak.name && <div className="muted">{peak.name}</div>}
        <div style={{ marginTop: 16 }}>
          <StatRow
            stats={[
              { label: "Altitud", value: peak.ele != null ? fmtMeters(peak.ele) : "—", unit: peak.ele != null ? "m" : undefined },
              { label: "Veces", value: fmtInt(ascents.length) },
              { label: "Primera vez", value: first ? fmtDateShort(first.summitedAt) : "—" },
            ]}
          />
        </div>
      </div>

      {ascents.length > 0 && (
        <>
          <SectionHeader title={ascents.length === 1 ? "Tu ascensión" : `Tus ${ascents.length} ascensiones`} />
          <div className="list">
            {ascents.map((a, i) => {
              const row = (
                <>
                  <Flag size={18} strokeWidth={1.4} className="accent" />
                  <div className="grow">
                    <div className="title">{fmtDate(a.summitedAt)}</div>
                    <div className="meta">A las {fmtTime(a.summitedAt)}{a.note ? ` · ${a.note}` : ""}</div>
                  </div>
                </>
              );
              return a.activityId ? (
                <Link key={a.id} to={`/actividad/${a.activityId}`} className="row-item link appear" style={stagger(i)}>
                  {row}
                  <span className="accent" style={{ fontSize: 13, fontWeight: 500 }}>Ver salida</span>
                </Link>
              ) : (
                <div key={a.id} className="row-item">
                  {row}
                </div>
              );
            })}
          </div>
        </>
      )}
    </div>
  );
}
