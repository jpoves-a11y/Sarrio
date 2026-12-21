import { useEffect, useMemo, useState } from "react";
import { Link } from "react-router";
import { Heart, MessageCircle, MountainSnow, Search, Send, Trash2, UserPlus, Users } from "lucide-react";
import { api } from "../api/api";
import type { FeedComment, FeedItem, Person } from "../api/types";
import { useSession } from "../auth/session";
import { Avatar, EmptyState, ErrorBox, Loading, PageHead, SectionHeader, stagger, UserLink } from "../design/components";
import { sportTitle } from "../kit/sport";
import { medalIcon } from "../lib/achievements";
import { fmtDuration, fmtKm, fmtMeters, fmtRelative, plural } from "../lib/format";
import { useAsync } from "../lib/useAsync";
import { BadgeMedal } from "./badges";
import { refreshCounts } from "../app/Shell";

/** Amigos: lo que hacen tus amigos (el feed) y tus amigos, solicitudes y búsqueda. */
export function Friends() {
  const feed = useAsync(() => api.feed(), []);
  const [items, setItems] = useState<FeedItem[]>([]);
  const [next, setNext] = useState<number | null>(null);
  const [loadingMore, setLoadingMore] = useState(false);

  useEffect(() => {
    if (feed.data) {
      setItems(feed.data.items);
      setNext(feed.data.nextBefore);
    }
  }, [feed.data]);
  // Abrir Amigos cuenta como «visto»
  useEffect(() => {
    void api.markFeedSeen().then(refreshCounts, () => undefined);
  }, []);

  return (
    <div className="page">
      <PageHead title="Amigos" />
      <div className="friends-layout">
        <section>
          {feed.loading && !feed.data ? (
            <Loading />
          ) : feed.error ? (
            <ErrorBox error={feed.error} retry={feed.reload} />
          ) : items.length === 0 ? (
            <EmptyState icon={Users} title="Aún no hay nada por aquí" message="Cuando tus amigos suban salidas, cimas o emblemas, aparecerán aquí." />
          ) : (
            <div className="feed">
              {items.map((item, i) => (
                <FeedCard key={item.id} item={item} index={i} onChange={(it) => setItems((list) => list.map((x) => (x.id === it.id ? it : x)))} />
              ))}
              {next != null && (
                <div className="center" style={{ padding: "16px 0" }}>
                  <button
                    className="btn secondary"
                    disabled={loadingMore}
                    onClick={async () => {
                      setLoadingMore(true);
                      try {
                        const page = await api.feed(next);
                        setItems((l) => [...l, ...page.items]);
                        setNext(page.nextBefore);
                      } finally {
                        setLoadingMore(false);
                      }
                    }}
                  >
                    {loadingMore ? "Cargando…" : "Ver más"}
                  </button>
                </div>
              )}
            </div>
          )}
        </section>
        <aside>
          <FriendsPanel />
        </aside>
      </div>
    </div>
  );
}

/** Una entrada del feed: salida (con su ruta dibujada), cima, emblema o reto completado. */
export function FeedCard({ item, index = 0, onChange }: { item: FeedItem; index?: number; onChange: (it: FeedItem) => void }) {
  const [showComments, setShowComments] = useState(false);
  const a = item.activity;
  const toggleLike = async () => {
    const liked = !item.likedByMe;
    onChange({ ...item, likedByMe: liked, likeCount: item.likeCount + (liked ? 1 : -1) });
    try {
      if (liked) await api.like(item.id);
      else await api.unlike(item.id);
    } catch {
      onChange(item);
    }
  };

  return (
    <article className="feed-card appear" style={stagger(index)}>
      <header className="feed-head">
        <UserLink user={item.actor}>
          <Avatar user={item.actor} size={40} />
        </UserLink>
        <div className="grow">
          <UserLink user={item.actor}>
            <b>{item.actor.displayName}</b>
          </UserLink>
          <div className="meta muted">{fmtRelative(item.at)}{a ? ` · ${sportTitle(a.sportType)}` : ""}</div>
        </div>
      </header>

      {item.kind === "activity" && a && (
        <Link to={`/actividad/${a.id}`} className="feed-activity">
          <h3>{a.title ?? sportTitle(a.sportType)}</h3>
          <div className="feed-figures num">
            <span>
              <b>{fmtKm(a.distanceM)}</b> km
            </span>
            <span>
              <b>{fmtMeters(a.elevGainM)}</b> m D+
            </span>
            {a.durationS != null && (
              <span>
                <b>{fmtDuration(a.durationS)}</b>
              </span>
            )}
          </div>
          {item.route && item.route.length > 0 && <RouteSketch route={item.route} summits={(item.ascents ?? []).map((x) => x.peak)} />}
        </Link>
      )}
      {(item.ascents ?? []).length > 0 && (
        <div className="summit-tags" style={{ marginTop: 10 }}>
          {item.ascents!.map((x) => (
            <Link key={x.id} to={`/pico/${x.peak.id}`} state={{ peak: x.peak }} className="chip accent">
              <MountainSnow size={12} /> {x.peak.nameEs ?? x.peak.name}
              {x.peak.ele != null && <span className="num"> · {fmtMeters(x.peak.ele)} m</span>}
            </Link>
          ))}
        </div>
      )}
      {item.kind === "badge" && item.badge && (
        <div className="feed-badge">
          <BadgeMedal badge={item.badge} size={72} earned />
          <div>
            <div className="muted" style={{ fontSize: 13 }}>Ha conseguido un emblema</div>
            <b>{item.badge.name}</b>
            <div className="muted" style={{ fontSize: 13 }}>{item.badge.description}</div>
          </div>
        </div>
      )}
      {item.kind === "challenge_completed" && item.challenge && (
        <Link to={`/logros/retos/${item.challenge.id}`} className="feed-badge">
          <BadgeMedal icon={medalIcon({ ...item.challenge, kind: item.challenge.kind as "metric" | "peaks", metric: null })} size={72} earned />
          <div>
            <div className="muted" style={{ fontSize: 13 }}>Ha completado un reto</div>
            <b>{item.challenge.title}</b>
          </div>
        </Link>
      )}
      {(item.achievements ?? []).length > 0 && (
        <div className="feed-achievements">
          {item.achievements!.map((ach) =>
            ach.badge ? (
              <span key={ach.id} className="chip" title={ach.badge.description}>
                <BadgeMedal badge={ach.badge} size={18} earned /> {ach.badge.name}
              </span>
            ) : ach.challenge ? (
              <span key={ach.id} className="chip">
                {ach.challenge.title}
              </span>
            ) : null,
          )}
        </div>
      )}

      <footer className="feed-actions">
        <button className={`btn ghost small ${item.likedByMe ? "liked" : ""}`} onClick={toggleLike} aria-pressed={item.likedByMe}>
          <Heart size={17} fill={item.likedByMe ? "currentColor" : "none"} /> <span className="num">{item.likeCount || ""}</span>
        </button>
        <button className="btn ghost small" onClick={() => setShowComments((s) => !s)}>
          <MessageCircle size={17} /> <span className="num">{item.commentCount || ""}</span>
        </button>
      </footer>
      {showComments && <Comments item={item} onCount={(n) => onChange({ ...item, commentCount: n })} />}
    </article>
  );
}

/** La ruta dibujada en pequeño, con sus cimas (para el feed, sin cargar un mapa por entrada). */
function RouteSketch({ route, summits }: { route: number[][][]; summits: { lat: number; lon: number }[] }) {
  const { paths, dots } = useMemo(() => {
    const all = route.flat();
    let minLat = Infinity, maxLat = -Infinity, minLon = Infinity, maxLon = -Infinity;
    for (const [lat, lon] of all) {
      minLat = Math.min(minLat, lat!);
      maxLat = Math.max(maxLat, lat!);
      minLon = Math.min(minLon, lon!);
      maxLon = Math.max(maxLon, lon!);
    }
    const k = Math.cos((((minLat + maxLat) / 2) * Math.PI) / 180);
    const w = Math.max(1e-6, (maxLon - minLon) * k);
    const h = Math.max(1e-6, maxLat - minLat);
    const s = Math.min(560 / w, 200 / h);
    const ox = (600 - w * s) / 2, oy = (240 - h * s) / 2;
    const px = (lat: number, lon: number) => [ox + (lon - minLon) * k * s, oy + (maxLat - lat) * s];
    return {
      paths: route.map((seg) => seg.map(([lat, lon], i) => `${i ? "L" : "M"}${px(lat!, lon!).map((v) => v.toFixed(1)).join(",")}`).join(" ")),
      dots: summits.map((p) => px(p.lat, p.lon)),
    };
  }, [route, summits]);
  return (
    <svg className="route-sketch" viewBox="0 0 600 240" role="img" aria-label="Ruta">
      {paths.map((d, i) => (
        <path key={i} d={d} className="casing" />
      ))}
      {paths.map((d, i) => (
        <path key={`l${i}`} d={d} className="line" />
      ))}
      {dots.map(([x, y], i) => (
        <circle key={i} cx={x} cy={y} r={6} className="dot" />
      ))}
    </svg>
  );
}

function Comments({ item, onCount }: { item: FeedItem; onCount: (n: number) => void }) {
  const { me } = useSession();
  const list = useAsync(() => api.comments(item.id), [item.id]);
  const [text, setText] = useState("");
  const [sending, setSending] = useState(false);
  const comments = list.data ?? [];
  const send = async () => {
    const body = text.trim();
    if (!body) return;
    setSending(true);
    try {
      const c = await api.addComment(item.id, body);
      list.setData((l) => [...(l ?? []), c]);
      onCount(comments.length + 1);
      setText("");
    } finally {
      setSending(false);
    }
  };
  const remove = async (c: FeedComment) => {
    await api.deleteComment(c.id);
    list.setData((l) => (l ?? []).filter((x) => x.id !== c.id));
    onCount(comments.length - 1);
  };
  return (
    <div className="comments">
      {comments.map((c) => (
        <div key={c.id} className="comment">
          <Avatar user={c.author} size={28} />
          <div className="grow">
            <b>{c.author.displayName}</b> <span className="muted" style={{ fontSize: 12 }}>{fmtRelative(c.createdAt)}</span>
            <p>{c.body}</p>
          </div>
          {(c.author.id === me?.id || item.actor.id === me?.id) && (
            <button className="btn ghost small" onClick={() => remove(c)} aria-label="Borrar comentario">
              <Trash2 size={14} />
            </button>
          )}
        </div>
      ))}
      <form
        className="comment-form"
        onSubmit={(e) => {
          e.preventDefault();
          void send();
        }}
      >
        <input className="input" placeholder="Escribe un comentario" maxLength={500} value={text} onChange={(e) => setText(e.target.value)} />
        <button className="btn primary small" disabled={sending || !text.trim()} aria-label="Enviar">
          <Send size={15} />
        </button>
      </form>
    </div>
  );
}

function FriendsPanel() {
  const friends = useAsync(() => api.friends(), []);
  const [query, setQuery] = useState("");
  const search = useAsync(() => (query.trim().length >= 2 ? api.searchUsers(query.trim()) : Promise.resolve([] as Person[])), [query]);

  const act = async (fn: () => Promise<unknown>) => {
    await fn();
    friends.reload();
    if (query.trim().length >= 2) search.reload();
  };

  return (
    <>
      <div className="search-box">
        <Search size={16} />
        <input className="input" placeholder="Busca por nombre o usuario" value={query} onChange={(e) => setQuery(e.target.value)} />
      </div>
      {query.trim().length >= 2 && (
        <div className="list" style={{ marginTop: 6 }}>
          {(search.data ?? []).map((p) => (
            <PersonRow key={p.id} person={p}>
              {p.friendStatus === "none" && (
                <button className="btn primary small" onClick={() => act(() => api.sendFriendRequest(p.id))}>
                  <UserPlus size={15} /> Añadir
                </button>
              )}
              {p.friendStatus === "incoming" && (
                <button className="btn primary small" onClick={() => act(() => api.acceptFriend(p.id))}>
                  Aceptar
                </button>
              )}
              {p.friendStatus === "outgoing" && <span className="muted" style={{ fontSize: 12 }}>Enviada</span>}
              {p.friendStatus === "friends" && <span className="muted" style={{ fontSize: 12 }}>Amigos</span>}
            </PersonRow>
          ))}
          {search.data && search.data.length === 0 && <p className="muted" style={{ fontSize: 13, padding: "8px 0" }}>Nadie con ese nombre.</p>}
        </div>
      )}

      {(friends.data?.incoming.length ?? 0) > 0 && (
        <>
          <SectionHeader title="Solicitudes" />
          {friends.data!.incoming.map((p) => (
            <PersonRow key={p.id} person={p}>
              <button className="btn primary small" onClick={() => act(() => api.acceptFriend(p.id))}>
                Aceptar
              </button>
              <button className="btn ghost small" onClick={() => act(() => api.removeFriend(p.id))}>
                No
              </button>
            </PersonRow>
          ))}
        </>
      )}

      <SectionHeader title={friends.data ? plural(friends.data.friends.length, "amigo", "amigos") : "Amigos"} />
      {friends.loading && !friends.data ? (
        <Loading />
      ) : (
        <>
          {friends.data?.friends.map((p) => <PersonRow key={p.id} person={p} />)}
          {friends.data?.friends.length === 0 && <p className="muted" style={{ fontSize: 13 }}>Busca a tus compañeros de cordada arriba.</p>}
        </>
      )}
      {(friends.data?.outgoing.length ?? 0) > 0 && (
        <>
          <SectionHeader title="Enviadas" />
          {friends.data!.outgoing.map((p) => (
            <PersonRow key={p.id} person={p}>
              <button className="btn ghost small" onClick={() => act(() => api.removeFriend(p.id))}>
                Cancelar
              </button>
            </PersonRow>
          ))}
        </>
      )}
    </>
  );
}

function PersonRow({ person, children }: { person: Person; children?: React.ReactNode }) {
  return (
    <div className="row-item">
      <UserLink user={person}>
        <Avatar user={person} size={36} />
      </UserLink>
      <div className="grow">
        <UserLink user={person}>
          <div className="title" style={{ fontSize: 14 }}>{person.displayName}</div>
        </UserLink>
        <div className="meta">@{person.username}{person.city ? ` · ${person.city}` : ""}</div>
      </div>
      {children}
    </div>
  );
}
