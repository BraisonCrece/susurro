struct EvalSample {
    enum Kind: String {
        case multiIdea = "multi-idea"
        case singleIdea = "single idea"
        case shortControl = "short control"
    }

    let id: String
    let kind: Kind
    let language: String
    var context: String? = nil
    let transcript: String
}

extension EvalSample {
    static let all: [EvalSample] = [
        EvalSample(id: "es-email-equipo", kind: .multiIdea, language: "Spanish", transcript: """
        hola equipo eh os escribo para comentaros tres cosas de esta semana lo primero es que el \
        lunes cambiamos la reunión de planificación a las diez y media porque a las nueve tenemos \
        la llamada con el cliente y no da tiempo a todo y luego lo segundo pues que ya está \
        desplegada la nueva versión del panel de facturas en preproducción así que si podéis \
        probarla antes del jueves mejor sobre todo la parte de los filtros por fecha que es la \
        que más ha cambiado y bueno lo último es que Laura se va de vacaciones a partir del día \
        veinte así que las dudas de soporte durante esas dos semanas las lleva Pablo un saludo
        """),
        EvalSample(id: "es-slack-un-tema", kind: .singleIdea, language: "Spanish", transcript: """
        oye he estado mirando lo del error de las exportaciones y creo que ya sé lo que pasa \
        resulta que cuando el fichero tiene más de diez mil filas el proceso se queda sin memoria \
        porque carga todo de golpe antes de escribir y entonces el servidor lo mata y por eso a \
        veces sale vacío y otras veces sale cortado la solución sería ir escribiendo por bloques \
        en vez de cargarlo todo que además es lo que hacíamos antes del cambio de librería así \
        que no debería costar mucho volver a eso
        """),
        EvalSample(id: "es-notas-enumeracion", kind: .multiIdea, language: "Spanish", transcript: """
        notas para el viaje del sábado eh salimos a las ocho desde casa de mis padres y paramos a \
        comer en Burgos más o menos a la una para el coche hay que llevar uno las cadenas dos el \
        cargador del móvil tres agua y algo de fruta y cuatro la documentación del seguro y otra \
        cosa que no se me olvide llamar el viernes al hotel para confirmar que la habitación tiene \
        cuna porque la última vez nos dijeron que sí y luego no había
        """),
        EvalSample(id: "es-explicacion", kind: .multiIdea, language: "Spanish", transcript: """
        te explico cómo funciona lo de las copias de seguridad porque sé que es un lío cada noche \
        a las dos el servidor hace una copia completa de la base de datos y la guarda comprimida \
        en el disco externo y eso se queda ahí siete días y luego se borra sola y aparte de eso \
        los domingos se sube una copia a la nube que se guarda tres meses así que si alguna vez se \
        borra algo sin querer lo normal es tirar de la copia de la noche anterior y si es algo más \
        antiguo pues ya habría que bajar la de la nube que tarda bastante más en restaurarse como \
        una hora o así
        """),
        EvalSample(id: "es-autocorreccion", kind: .multiIdea, language: "Spanish", transcript: """
        buenas Andrés te cuento cómo quedamos para la mudanza el camión llega el viernes a las \
        nueve no espera a las diez y lo primero que hay que bajar son los muebles grandes del \
        salón y después las cajas de la cocina y por otro lado necesito que me digas si te puedes \
        quedar con las llaves del trastero hasta el lunes porque yo me voy el sábado temprano y \
        no vuelvo hasta el domingo por la noche y no quiero dejarlas en el buzón
        """),
        EvalSample(id: "es-contexto-cursor", kind: .multiIdea, language: "Spanish",
                   context: "Hola Marta, gracias por el resumen de ayer.", transcript: """
        te comento un par de cosas que se me quedaron en el tintero lo del presupuesto ya está \
        aprobado así que podemos encargar las pantallas nuevas esta misma semana y que las \
        traigan antes de fin de mes y luego lo de la formación del equipo nuevo creo que es mejor \
        hacerla en dos tardes en vez de un día entero porque si no se satura la gente y no se \
        queda con nada ya me dices qué te parece
        """),
        EvalSample(id: "es-control-corto", kind: .shortControl, language: "Spanish", transcript: """
        vale pues entonces quedamos mañana a las cinco en la puerta del cine y si llegas antes me \
        escribes y te espero dentro
        """),
        EvalSample(id: "es-resumen-reunion", kind: .multiIdea, language: "Spanish", transcript: """
        resumen de la reunión de hoy eh hablamos primero del lanzamiento de la aplicación que se \
        retrasa una semana porque falta la revisión de la tienda y no queremos arriesgarnos a \
        salir con fallos y después estuvimos viendo los números del mes pasado que están bastante \
        bien las ventas subieron un doce por ciento aunque los gastos de publicidad también \
        subieron así que el margen se queda más o menos igual y al final Carlos propuso contratar \
        a alguien de soporte a media jornada y quedamos en que él prepara la descripción del \
        puesto para la próxima semana
        """),
        EvalSample(id: "es-mensaje-amigo", kind: .multiIdea, language: "Spanish", transcript: """
        oye qué tal todo hace mil que no hablamos te escribía porque el mes que viene voy a estar \
        unos días por Valencia por trabajo y me encantaría verte si te viene bien podríamos cenar \
        el miércoles o el jueves y así me enseñas ese sitio del que me hablaste y por cierto al \
        final me compré la bici que te dije la de montaña y estoy encantado ya he hecho un par de \
        rutas por el monte y aunque acabo reventado se pasa genial
        """),
        EvalSample(id: "es-estado-proyecto", kind: .multiIdea, language: "Spanish", transcript: """
        actualización del proyecto de la web nueva el diseño de la página de inicio ya está \
        cerrado y aprobado por marketing así que esta semana empezamos a maquetarlo lo que nos \
        está bloqueando es el tema de los textos legales porque el departamento jurídico todavía \
        no nos ha mandado la versión final de la política de privacidad y sin eso no podemos \
        publicar nada y en cuanto a fechas si nos llega todo antes del día quince creo que \
        llegamos al lanzamiento de principios de mes sin problema pero si se retrasa más habría \
        que moverlo
        """),
        EvalSample(id: "en-email-team", kind: .multiIdea, language: "English", transcript: """
        hi everyone uh quick update on a few things first the office will be closed next friday \
        for maintenance so please plan to work from home that day and make sure you take your \
        laptops with you on thursday second the new expense tool goes live on the first of the \
        month and you will get an email with your login details and a short guide so please \
        submit any old receipts through the current system before then and finally thanks to \
        everyone who helped with the client workshop last week the feedback was really positive \
        and they already asked us for a follow up session
        """),
        EvalSample(id: "en-explanation", kind: .multiIdea, language: "English", transcript: """
        so the way the onboarding works is pretty simple when a new customer signs up they get a \
        welcome email with a link to set up their account and then the system creates a sample \
        project for them so they have something to play with right away and after that during \
        the first week they get three short emails with tips and if they haven't logged in by day \
        five someone from the support team gives them a call to see if they need any help and in \
        our experience that call is what makes the biggest difference
        """),
    ]
}
