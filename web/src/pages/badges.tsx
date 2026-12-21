import { Lock } from "lucide-react";
import art from "../badges/art.json";

const ART = art as Record<string, string>;

/**
 * El medallón de un emblema o de un reto (como `BadgeMedal.swift`), con los mismos dibujos que la
 * app (`tools/badges`). Conseguido: el metal en color. Bloqueado: gris y apagado, con un anillo de
 * acento que marca lo que llevas.
 */
export function BadgeMedal({
  badge,
  icon,
  size = 76,
  earned,
  progress,
}: {
  badge?: { id: string; icon?: string };
  icon?: string;
  size?: number;
  earned: boolean;
  progress?: number | null;
}) {
  const name = icon ?? badge?.icon ?? (badge ? `badge-${badge.id}` : "");
  const svg = ART[name] ?? ART["challenge-generic-summits"] ?? "";
  const ring = Math.max(1.5, size * 0.025);
  const r = size / 2 - ring / 2;
  const c = 2 * Math.PI * r;
  return (
    <div className={`medal ${earned ? "earned" : "locked"}`} style={{ width: size, height: size }} aria-hidden>
      <div className="art" dangerouslySetInnerHTML={{ __html: svg }} />
      {!earned && progress != null && progress > 0 && (
        <svg className="ring" width={size} height={size}>
          <circle cx={size / 2} cy={size / 2} r={r} fill="none" stroke="var(--separator)" strokeWidth={ring} />
          <circle
            cx={size / 2}
            cy={size / 2}
            r={r}
            fill="none"
            stroke="var(--accent)"
            strokeWidth={ring}
            strokeLinecap="round"
            strokeDasharray={`${Math.min(1, progress) * c} ${c}`}
            transform={`rotate(-90 ${size / 2} ${size / 2})`}
          />
        </svg>
      )}
      {!earned && !(progress && progress > 0) && <Lock className="lock" size={Math.max(10, size * 0.13)} strokeWidth={1.6} />}
    </div>
  );
}
