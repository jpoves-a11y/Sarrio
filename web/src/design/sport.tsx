import { Bike, Footprints, Mountain, MountainSnow, Snowflake, Activity as ActivityIcon, type LucideIcon } from "lucide-react";

/** Icono de línea fina por deporte. */
const ICONS: Record<string, LucideIcon> = {
  hiking: Footprints,
  mountaineering: MountainSnow,
  trail_running: Mountain,
  running: Footprints,
  walking: Footprints,
  cycling: Bike,
  backcountry_skiing: Snowflake,
  skiing: Snowflake,
  snowshoeing: Snowflake,
  climbing: Mountain,
};

export function SportIcon({ sport, size = 18 }: { sport: string; size?: number }) {
  const Icon = ICONS[sport] ?? ActivityIcon;
  return <Icon size={size} strokeWidth={1.5} className="accent" />;
}
