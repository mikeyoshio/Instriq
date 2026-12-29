import '../models/instrument.dart';

/// Peces del catàleg que també fan servir altres camps: una Kelly és la
/// mateixa en un hospital o en un quiròfan de
/// campanya, i no es duplica. Cada peça manté la seva especialitat; aquí només
/// s'hi afegeix l'etiqueta. `tool/generate_vademecum.dart` llegeix aquest fitxer
/// com a text: un id per línia.
const Map<Specialty, Set<String>> kSharedInstruments = {
  Specialty.militar: {
    'bisturi',
    'hoja-bisturi',
    'tijera-mayo',
    'tijera-metzenbaum',
    'pinza-kelly',
    'pinza-kocher',
    'pinza-mosquito',
    'pinza-allis',
    'pinza-satinsky',
    'clamp-bulldog',
    'pinza-debakey',
    'clamp-aortico',
    'portaagujas-mayo-hegar',
    'separador-balfour',
    'separador-finochietto',
    'separador-farabeuf',
    'separador-richardson',
    'separador-weitlaner',
    'sierra-gigli',
    'fijador-externo',
    'shunt-carotideo',
    'cateter-fogarty',
    'drenaje-toracico-sello-agua',
    'valvula-heimlich',
    'bolsa-bogota',
    'terapia-presion-negativa-vac',
    'compresa-laparotomia',
    'gasa-quirurgica-radiopaca',
    'kit-cricotirotomia',
    'videolaringoscopio',
    'tubo-endotraqueal',
    'mascarilla-laringea-igel',
    'canula-nasofaringia',
    'bolsa-reanimacion-autoinflable',
    'infusor-rapid-alt-flux',
    'calentador-fluidos-iv',
    'ecografo-anestesia-regional',
    'pulsioximetro',
    'monitor-constantes-vitales',
    'desfibrilador-monitor',
    'torniquete-neumatico',
    'tijera-vendajes-lister',
    'acceso-intraoseo',
    'gubia-osea',
    'craneotomo',
    'perforador-craneal',
  },
};

/// La pròpia i les compartides. Fer-la servir per filtrar per especialitat.
bool isInSpecialty(Instrument instrument, Specialty specialty) =>
    instrument.specialty == specialty || (kSharedInstruments[specialty]?.contains(instrument.id) ?? false);

List<Specialty> specialtiesOf(Instrument instrument) => [
      instrument.specialty,
      for (final e in kSharedInstruments.entries)
        if (e.key != instrument.specialty && e.value.contains(instrument.id)) e.key,
    ];
