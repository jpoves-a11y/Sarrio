import { useEffect, useMemo, useRef, useState } from "react";
import { useNavigate } from "react-router";
import { renderSVG } from "uqr";
import { RefreshCw, ScanLine, Smartphone } from "lucide-react";
import { api } from "../api/api";
import { session } from "../auth/session";
import { ErrorBox, Spinner } from "../design/components";
import { TerrainMap } from "../map/TerrainMap";

type Pending = { code: string; pollToken: string; expiresAt: number; qrUrl: string };

/** «K7QFM2XP» → «K7QF-M2XP». */
const pretty = (code: string) => `${code.slice(0, 4)}-${code.slice(4)}`;

/**
 * Entrar desde el ordenador: un QR que se escanea con el iPhone (como WhatsApp Web).
 * La web consulta cada 2 s si ya se ha aprobado; al caducar (5 min) pide otro código.
 */
export function Login() {
  const navigate = useNavigate();
  const [pending, setPending] = useState<Pending | null>(null);
  const [error, setError] = useState<Error | null>(null);
  const [now, setNow] = useState(Date.now());
  const generation = useRef(0);

  const start = () => {
    const run = ++generation.current;
    setError(null);
    setPending(null);
    api.webLoginStart().then(
      (p) => run === generation.current && setPending(p),
      (e: Error) => run === generation.current && setError(e),
    );
  };

  useEffect(start, []);

  // Consulta hasta que el iPhone lo apruebe
  useEffect(() => {
    if (!pending) return;
    let alive = true;
    const tick = async () => {
      if (!alive) return;
      setNow(Date.now());
      try {
        const { status, data } = await api.webLoginPoll(pending.pollToken);
        if (!alive) return;
        if (status === 200 && data) {
          session.signIn(data.token, data.user);
          navigate("/cumbres", { replace: true });
          return;
        }
        if (status === 410 || Date.now() > pending.expiresAt) {
          start();
          return;
        }
      } catch {
        // Sin conexión: se vuelve a intentar
      }
      timer = setTimeout(tick, 2000);
    };
    let timer = setTimeout(tick, 1500);
    return () => {
      alive = false;
      clearTimeout(timer);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [pending]);

  const qr = useMemo(() => (pending ? renderSVG(pending.qrUrl, { border: 1, ecc: "M", pixelSize: 6 }) : null), [pending]);
  const secondsLeft = pending ? Math.max(0, Math.round((pending.expiresAt - now) / 1000)) : 0;

  return (
    <div className="login">
      <TerrainMap
        fixedSatellite
        className="login-map"
        quiet
        interactive={false}
        center={[0.0333, 42.6567]}
        zoom={11.6}
        pitch={68}
        bearing={-35}
        look={{ places: false, exaggeration: 1.5 }}
        onReady={(map) => {
          // Un giro lento alrededor del Monte Perdido
          let bearing = map.getBearing();
          const spin = () => {
            if (!map.getContainer().isConnected) return;
            bearing -= 0.02;
            map.setBearing(bearing);
            requestAnimationFrame(spin);
          };
          requestAnimationFrame(spin);
        }}
      />
      <div className="login-card card floating appear">
        <div className="brand" style={{ padding: 0, marginBottom: 20 }}>
          <img className="mark" src="/brand/sarrio-mark.svg" alt="" />
          <img className="word" src="/brand/wordmark.png" alt="Sarrio" />
        </div>
        <h1 style={{ fontSize: 26, fontWeight: 700 }}>Entra con tu iPhone</h1>
        <p className="muted" style={{ marginTop: 6 }}>
          Tu biblioteca de cumbres, también en el ordenador. Sin contraseñas: lo confirmas en la app.
        </p>

        <div className="qr-box">
          {error ? (
            <ErrorBox error={error} retry={start} />
          ) : qr ? (
            <div className="qr" dangerouslySetInnerHTML={{ __html: qr }} aria-label="Código QR para entrar" />
          ) : (
            <div className="qr placeholder">
              <Spinner />
            </div>
          )}
          {pending && (
            <div className="code-block">
              <div className="code num">{pretty(pending.code)}</div>
              <div className="muted" style={{ fontSize: 12 }}>
                Caduca en {Math.floor(secondsLeft / 60)}:{String(secondsLeft % 60).padStart(2, "0")}
                <button className="btn ghost small" onClick={start} aria-label="Otro código">
                  <RefreshCw size={14} />
                </button>
              </div>
            </div>
          )}
        </div>

        <ol className="login-steps">
          <li>
            <ScanLine strokeWidth={1.5} />
            <span>Apunta con la cámara del iPhone al código y toca «Abrir en Sarrio».</span>
          </li>
          <li>
            <Smartphone strokeWidth={1.5} />
            <span>
              O en la app: <b>Perfil › Ajustes › Conectar un ordenador</b>, y escribe el código.
            </span>
          </li>
        </ol>
      </div>
    </div>
  );
}
