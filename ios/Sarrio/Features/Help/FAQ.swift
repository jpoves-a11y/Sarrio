import SwiftUI

/// Preguntas frecuentes sobre cómo meter rutas en Sarrio. Las mismas en «Añadir rutas» y en Ajustes.
enum FAQ {
    struct Item: Identifiable, Hashable {
        var question: String
        var answer: String
        var id: String { question }
    }

    struct Group: Identifiable {
        var title: String
        var items: [Item]
        var id: String { title }
    }

    static let groups: [Group] = [
        Group(title: "Fuentes", items: [
            Item(
                question: "¿Por qué no me conecto a Strava?",
                answer: "Strava no deja que otras apps enseñen tus salidas a tus amigos, y en Sarrio las cumbres se comparten. Por eso traes tu historial con la exportación de tu cuenta: son tus datos."
            ),
            Item(
                question: "¿Cuánto tarda lo de Strava?",
                answer: "El correo de Strava suele llegar en unas horas. Con miles de salidas, la importación lleva un rato: deja la app abierta."
            ),
            Item(
                question: "¿Por qué Polar solo trae 30 días?",
                answer: "Polar solo comparte lo que sincronizas con Flow después de conectar Sarrio, y de los últimos 30 días. Lo anterior, expórtalo desde Polar Flow y súbelo."
            ),
            Item(
                question: "¿Cómo guardo una ruta de Wikiloc o Komoot para hacerla?",
                answer: "Desde el ordenador es gratis: descarga el GPX en wikiloc.com o komoot.com, pásalo al iPhone y ábrelo con Sarrio; elige «La quiero hacer». En sus apps del móvil, exportar es de pago. También puedes diseñarla en Sarrio."
            ),
            Item(
                question: "¿Y Garmin, Suunto o COROS?",
                answer: "Hemos pedido la conexión directa y estamos esperando. Mientras, exporta la salida desde su app y compártela con Sarrio."
            ),
        ]),
        Group(title: "Diseñar rutas", items: [
            Item(
                question: "¿Cómo diseño una ruta?",
                answer: "Toca el mapa para poner la salida, o elige uno de los aparcamientos que te sugerimos, y después las cimas o los puntos por los que quieres pasar. Arrastra un punto para cambiar la ruta y toca la ruta para meter uno en medio. Las cifras, el terreno y los avisos se rehacen al momento."
            ),
            Item(
                question: "¿Dónde quedan las rutas que diseño?",
                answer: "Guárdala con un nombre y la tendrás en Perfil › Mis rutas y en Cumbres › Por hacer. Solo la ves tú. Desde su ficha puedes editarla, descargarla para usarla sin conexión y seguirla con el GPS."
            ),
            Item(
                question: "¿Por qué sale un tramo en rojo?",
                answer: "Según OpenStreetMap, es un camino privado o de acceso restringido, como una finca o una pista con barrera. Sarrio pasa por él si es lo más corto y te avisa de cuántos metros son; si hay otro camino, te sugiere ir sin pisarlo."
            ),
            Item(
                question: "¿De dónde salen las rutas que traza Sarrio?",
                answer: "De los senderos y pistas de OpenStreetMap, el mapa libre que hacen sus usuarios, y el desnivel del relieve. Revísala antes de ir: puede haber caminos cerrados, perdidos o mal dibujados."
            ),
            Item(
                question: "¿Qué significan T1, T2… T6?",
                answer: "Es la escala de dificultad SAC que usa OpenStreetMap: de T1 (senderismo) a T6 (alpinismo difícil, escalada). Sarrio no traza por tramos T5 y T6 salvo que lo permitas."
            ),
        ]),
        Group(title: "En la montaña", items: [
            Item(
                question: "¿Puedo seguir una ruta sin cobertura?",
                answer: "Sí, si antes la descargas en su ficha: guardamos el mapa de satélite y el de senderos, con el relieve, a lo largo de la ruta. El GPS funciona sin cobertura."
            ),
            Item(
                question: "¿Cuánta batería gasta?",
                answer: "Con el mapa siempre en pantalla, bastante. Usa el modo ahorro (la luna): quita el mapa y deja que el iPhone bloquee la pantalla; el GPS, los avisos y la pantalla de bloqueo siguen."
            ),
            Item(
                question: "¿Y si iOS cierra la app a mitad de ruta?",
                answer: "La salida se va guardando en el iPhone mientras andas. Al abrir Sarrio te ofrecemos guardarla."
            ),
            Item(
                question: "¿Sustituye a un mapa?",
                answer: "No. Es una ayuda: lleva mapa, batería de sobra, mira el tiempo y dile a alguien adónde vas."
            ),
        ]),
        Group(title: "Cumbres", items: [
            Item(
                question: "¿Por qué no ha salido mi cumbre?",
                answer: "Hace falta una ruta con GPS que pase por la cima. Si la salida no tiene GPS, la señal falló arriba o el pico no está en OpenStreetMap, no podemos darla por buena."
            ),
            Item(
                question: "¿Puedo traer salidas antiguas?",
                answer: "Sí. Apple Health trae tu historial al conectarlo y la exportación de Strava, todo lo que tengas allí. Las cumbres antiguas cuentan igual."
            ),
        ]),
        Group(title: "Privacidad", items: [
            Item(
                question: "¿Quién ve mis rutas?",
                answer: "Lo que elijas en cada salida: solo tú, tus amigos o todos. Con las zonas privadas, nadie más ve el tramo de la ruta que pasa por ellas."
            ),
            Item(
                question: "¿Sarrio guarda mi cuenta de Strava?",
                answer: "No. No te pedimos la contraseña ni entramos en tu cuenta: solo leemos el ZIP que tú nos das."
            ),
        ]),
        Group(title: "Problemas", items: [
            Item(
                question: "¿Se duplican las salidas?",
                answer: "No. Si la misma salida llega por dos sitios (Apple Health y Strava, por ejemplo), la guardamos una vez."
            ),
            Item(
                question: "Se cortó la importación, ¿qué hago?",
                answer: "Vuelve a importar lo mismo. Lo que ya estaba subido se salta."
            ),
            Item(
                question: "Una salida de Apple Health no aparece",
                answer: "Solo entran las que tienen ruta GPS y las de montaña. Mira que la app con la que grabas guarde la ruta en Salud y que Sarrio tenga permiso en Ajustes › Salud."
            ),
        ]),
    ]
}

/// Las preguntas, agrupadas, que se despliegan al tocarlas.
struct FAQList: View {
    var body: some View {
        VStack(spacing: Theme.Spacing.l) {
            ForEach(FAQ.groups) { group in
                VStack(spacing: 0) {
                    SectionHeader(title: group.title)
                    ForEach(group.items) { FAQRow(item: $0) }
                }
            }
        }
    }
}

/// Una pregunta: al tocarla, aparece la respuesta debajo.
struct FAQRow: View {
    var item: FAQ.Item
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Button {
                withAnimation(Theme.Motion.spring) { open.toggle() }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.m) {
                    Text(item.question)
                        .font(.sarrio(16, .semibold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(Theme.Colors.accent)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.selection, trigger: open)
            if open {
                Text(item.answer)
                    .font(.sarrio(15))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.vertical, Theme.Spacing.m)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.Colors.separator).frame(height: 0.5) }
    }
}

/// Ajustes › Preguntas frecuentes.
struct FAQView: View {
    var body: some View {
        ScrollView {
            FAQList()
                .padding(.horizontal, Theme.Spacing.m)
                .padding(.vertical, Theme.Spacing.l)
        }
        .background(Theme.Colors.page)
        .navigationTitle("Preguntas frecuentes")
        .navigationBarTitleDisplayMode(.inline)
    }
}
