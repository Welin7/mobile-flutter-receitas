import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

late Database db;
late Directory pasta;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  pasta = await getApplicationDocumentsDirectory();
  db = await openDatabase(
    p.join(await getDatabasesPath(), 'receitas.db'),
    version: 1,
    onCreate: (d, _) => d.execute(
        'CREATE TABLE receitas(id INTEGER PRIMARY KEY AUTOINCREMENT, '
        'nome TEXT, categoria TEXT, ingredientes TEXT, preparo TEXT, '
        'observacoes TEXT, foto TEXT)'),
  );
  runApp(const MyApp());
}

const campos = {
  'nome': 'Nome da receita',
  'categoria': 'Categoria',
  'ingredientes': 'Ingredientes (um por linha)',
  'preparo': 'Modo de preparo',
  'observacoes': 'Observações',
};

// Permite buscar "pao" e encontrar "pão".
String simples(String s) {
  const de = 'áàâãéêíóôõúç';
  const para = 'aaaaeeiooouc';
  var r = s.toLowerCase();
  for (var i = 0; i < de.length; i++) {
    r = r.replaceAll(de[i], para[i]);
  }
  return r;
}

File arquivo(String nome) => File(p.join(pasta.path, nome));

// Troque aqui se o Google mudar o nome do modelo.
// Se o primeiro estiver ocupado, o app tenta os seguintes.
const modelos = [
  'gemini-3.5-flash-lite',
  'gemini-3.8-flash',
  'gemini-3.1-flash-lite',
];
const categorias = ['Bolos', 'Doces', 'Salgados', 'Pães', 'Bebidas', 'Outros'];

Future<Map<String, dynamic>> lerReceita(File foto, String chave) async {
  Future<http.Response> pedir(String modelo) async => http
      .post(
        Uri.parse('https://generativelanguage.googleapis.com/v1beta/'
            'models/$modelo:generateContent'),
        headers: {'Content-Type': 'application/json', 'x-goog-api-key': chave},
        body: jsonEncode({
          'contents': [
            {
              'parts': [
                {
                  'text': 'Transcreva a receita manuscrita da foto, em '
                      'português, sem inventar nem converter medidas. Onde não '
                      'conseguir ler, escreva [ilegível]. Responda em JSON com '
                      'os textos: nome, categoria (uma de: '
                      '${categorias.join(', ')}), ingredientes (um por linha), '
                      'preparo, observacoes.'
                },
                {
                  'inline_data': {
                    'mime_type': 'image/jpeg',
                    'data': base64Encode(await foto.readAsBytes()),
                  }
                },
              ]
            }
          ],
          'generationConfig': {
            'responseMimeType': 'application/json',
            'responseSchema': {
              'type': 'OBJECT',
              'properties': {
                for (final c in campos.keys) c: {'type': 'STRING'}
              },
              'required': campos.keys.toList(),
            },
          },
        }),
      )
      .timeout(const Duration(seconds: 60));

  http.Response? ultima;
  for (final modelo in modelos) {
    final relogio = Stopwatch()..start();
    try {
      ultima = await pedir(modelo);
      debugPrint('$modelo respondeu ${ultima.statusCode} '
          'em ${relogio.elapsed.inSeconds}s');
      if (![404, 429, 500, 503].contains(ultima.statusCode)) break;
      await Future.delayed(const Duration(seconds: 3));
    } catch (e) {
      debugPrint('$modelo falhou em ${relogio.elapsed.inSeconds}s: $e');
    }
  }
  final resposta = ultima;
  if (resposta == null) {
    throw Exception('Nenhum modelo respondeu. Confira a internet do celular.');
  }
  if (resposta.statusCode != 200) {
    final fim = chave.length > 4 ? chave.substring(chave.length - 4) : chave;
    throw Exception('erro ${resposta.statusCode}. Chave usada: '
        '${chave.length} caracteres, final $fim');
  }
  final corpo = jsonDecode(utf8.decode(resposta.bodyBytes));
  final partes = corpo['candidates'][0]['content']['parts'] as List;
  return jsonDecode(partes.map((x) => x['text'] ?? '').join());
}

String limpar(String chave) =>
    chave.replaceAll(RegExp('[^A-Za-z0-9._-]'), '');

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    final cores = ColorScheme.fromSeed(seedColor: const Color(0xFF7A2E45));
    return MaterialApp(
      title: 'Receitas',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: cores,
        appBarTheme: const AppBarTheme(centerTitle: false),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: cores.surfaceContainerHighest,
          // Com esta borda, o título sobe sem sair da caixa.
          border: UnderlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide.none),
          contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        ),
      ),
      home: const Lista(),
    );
  }
}

class Lista extends StatefulWidget {
  const Lista({super.key});

  @override
  State<Lista> createState() => _ListaState();
}

class _ListaState extends State<Lista> {
  List<Map<String, Object?>> receitas = [];
  String busca = '';
  String? filtro;

  @override
  void initState() {
    super.initState();
    carregar();
  }

  Future<void> carregar() async {
    final r = await db.query('receitas', orderBy: 'nome COLLATE NOCASE');
    if (mounted) setState(() => receitas = r);
  }

  Future<void> abrir(Widget tela) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => tela));
    carregar();
  }

  @override
  Widget build(BuildContext context) {
    final termo = simples(busca);
    final filtradas = receitas
        .where((r) => simples(
                '${r['nome']} ${r['categoria']} ${r['ingredientes']}')
            .contains(termo) &&
            (filtro == null || r['categoria'] == filtro))
        .toList();

    return Scaffold(
      appBar: AppBar(
          title: Text('Minhas receitas',
              style: Theme.of(context).textTheme.headlineMedium)),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => abrir(const Cadastro()),
        icon: const Icon(Icons.add),
        label: const Text('Nova receita'),
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: TextField(
            decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Buscar por nome ou ingrediente'),
            onChanged: (v) => setState(() => busca = v),
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(children: [
            for (final c in categorias)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: FilterChip(
                  label: Text(c),
                  selected: filtro == c,
                  onSelected: (v) => setState(() => filtro = v ? c : null),
                ),
              ),
          ]),
        ),
        Expanded(
          child: filtradas.isEmpty
              ? Center(
                  child: Text(receitas.isEmpty
                      ? 'Toque em "Nova receita" para começar.'
                      : 'Nenhuma receita encontrada.'))
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
                  itemCount: filtradas.length,
                  itemBuilder: (_, i) {
                    final r = filtradas[i];
                    final foto = r['foto'] as String?;
                    return Card(
                      margin: const EdgeInsets.only(bottom: 12),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => abrir(Detalhe(r)),
                        child: Row(children: [
                          SizedBox(
                            width: 88,
                            height: 88,
                            child: foto == null
                                ? const Icon(Icons.restaurant_menu, size: 32)
                                : Image.file(arquivo(foto),
                                    fit: BoxFit.cover, cacheWidth: 300),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('${r['nome']}',
                                    style:
                                        Theme.of(context).textTheme.titleMedium),
                                Text('${r['categoria']}'),
                              ],
                            ),
                          ),
                        ]),
                      ),
                    );
                  },
                ),
        ),
      ]),
    );
  }
}

class Detalhe extends StatelessWidget {
  final Map<String, Object?> receita;
  const Detalhe(this.receita, {super.key});

  Future<void> excluir(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Excluir esta receita?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancelar')),
          TextButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Excluir')),
        ],
      ),
    );
    if (ok != true) return;
    await db.delete('receitas', where: 'id = ?', whereArgs: [receita['id']]);
    if (context.mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final foto = receita['foto'] as String?;
    return Scaffold(
      appBar: AppBar(actions: [
        IconButton(
          tooltip: 'Editar',
          icon: const Icon(Icons.edit),
          onPressed: () => Navigator.pushReplacement(context,
              MaterialPageRoute(builder: (_) => Cadastro(receita: receita))),
        ),
        IconButton(
          tooltip: 'Excluir',
          icon: const Icon(Icons.delete),
          onPressed: () => excluir(context),
        ),
      ]),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text('${receita['nome']}',
            style: Theme.of(context).textTheme.headlineMedium),
        Text('${receita['categoria']}'),
        for (final c in ['ingredientes', 'preparo', 'observacoes'])
          if ('${receita[c]}'.isNotEmpty) ...[
            const SizedBox(height: 24),
            Text(campos[c]!.split(' (').first,
                style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            Text('${receita[c]}',
                style: const TextStyle(fontSize: 18, height: 1.5)),
          ],
        if (foto != null) ...[
          const SizedBox(height: 24),
          Text('Página do caderno',
              style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          InteractiveViewer(maxScale: 5, child: Image.file(arquivo(foto))),
        ],
      ]),
    );
  }
}

class Cadastro extends StatefulWidget {
  final Map<String, Object?>? receita;
  const Cadastro({super.key, this.receita});

  @override
  State<Cadastro> createState() => _CadastroState();
}

class _CadastroState extends State<Cadastro> {
  late final controles = {
    for (final c in campos.keys)
      c: TextEditingController(text: widget.receita?[c] as String? ?? '')
  };
  late String? foto = widget.receita?['foto'] as String?;
  bool lendo = false;

  void avisar(String texto) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(texto)));

  Future<void> explicar(String texto) => showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('A receita não foi lida'),
          content: SingleChildScrollView(child: SelectableText(texto)),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(c), child: const Text('Fechar'))
          ],
        ),
      );

  Future<void> removerFoto() async {
    final atual = foto!;
    setState(() => foto = null);
    // A foto já salva na receita só sai quando o usuário salvar.
    if (atual != widget.receita?['foto']) await arquivo(atual).delete();
  }

  Future<String?> obterChave({bool trocar = false}) async {
    final salvo = arquivo('chave.txt');
    if (!trocar && await salvo.exists()) return limpar(await salvo.readAsString());
    if (!mounted) return null;
    var digitada = '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Chave da API Gemini'),
        content: TextField(
            autocorrect: false,
            enableSuggestions: false,
            onChanged: (v) => digitada = limpar(v)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancelar')),
          FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Salvar chave')),
        ],
      ),
    );
    if (ok != true || digitada.isEmpty) return null;
    await salvo.writeAsString(digitada);
    return digitada;
  }

  Future<void> transcrever() async {
    final chave = await obterChave();
    if (chave == null || !mounted) return;
    setState(() => lendo = true);
    try {
      final dados = await lerReceita(arquivo(foto!), chave);
      if (!mounted) return;
      debugPrint('Resposta da IA: $dados');
      var preenchidos = 0;
      for (final e in controles.entries) {
        final v = dados[e.key];
        final texto = v is List ? v.join('\n') : '${v ?? ''}';
        if (texto.isNotEmpty) {
          e.value.text = texto;
          preenchidos++;
        }
      }
      if (preenchidos == 0) {
        await explicar('A IA não encontrou texto. Tente uma foto mais '
            'nítida, de perto e bem iluminada.');
      } else {
        avisar('Pronto. Confira as quantidades antes de salvar.');
      }
    } catch (e) {
      debugPrint('Falha na leitura: $e');
      if (mounted) await explicar('$e');
    } finally {
      if (mounted) setState(() => lendo = false);
    }
  }

  @override
  void dispose() {
    for (final c in controles.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> escolherFoto(ImageSource origem) async {
    final img = await ImagePicker()
        .pickImage(source: origem, maxWidth: 1600, maxHeight: 1600, imageQuality: 75);
    if (img == null) return;
    // Copia para a pasta do app, para a foto não se perder.
    final nome = '${DateTime.now().millisecondsSinceEpoch}.jpg';
    await File(img.path).copy(arquivo(nome).path);
    if (!mounted) return;
    setState(() => foto = nome);
    // Em receita nova, já lê a foto.
    if (widget.receita == null) await transcrever();
  }

  Future<void> salvar() async {
    if (controles['nome']!.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Informe o nome da receita.')));
      return;
    }
    final dados = <String, Object?>{
      for (final e in controles.entries) e.key: e.value.text.trim(),
      'foto': foto,
    };
    if (widget.receita == null) {
      await db.insert('receitas', dados);
    } else {
      await db.update('receitas', dados,
          where: 'id = ?', whereArgs: [widget.receita!['id']]);
    }
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title:
              Text(widget.receita == null ? 'Nova receita' : 'Editar receita'),
          actions: [
            IconButton(
                tooltip: 'Trocar chave da API',
                onPressed: () => obterChave(trocar: true),
                icon: const Icon(Icons.key)),
          ],
        ),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(children: [
            if (foto != null) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Image.file(arquivo(foto!),
                    height: 220, width: double.infinity, fit: BoxFit.cover),
              ),
              const SizedBox(height: 12),
            ],
            Wrap(spacing: 8, children: [
              FilledButton.tonalIcon(
                  onPressed:
                      lendo ? null : () => escolherFoto(ImageSource.camera),
                  icon: const Icon(Icons.photo_camera),
                  label: const Text('Tirar foto')),
              FilledButton.tonalIcon(
                  onPressed:
                      lendo ? null : () => escolherFoto(ImageSource.gallery),
                  icon: const Icon(Icons.photo),
                  label: const Text('Galeria')),
              if (foto != null)
                TextButton.icon(
                    onPressed: lendo ? null : removerFoto,
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('Remover foto')),
              if (foto != null)
                OutlinedButton.icon(
                    onPressed: lendo ? null : transcrever,
                    icon: const Icon(Icons.document_scanner),
                    label: const Text('Ler receita')),
            ]),
            if (lendo) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
              const Text('Lendo a receita... isso pode demorar um pouco.'),
            ],
            const SizedBox(height: 16),
            for (final c in campos.entries) ...[
              TextField(
                controller: controles[c.key],
                textCapitalization: TextCapitalization.sentences,
                minLines: c.key == 'ingredientes' || c.key == 'preparo' ? 4 : 1,
                maxLines: c.key == 'nome' || c.key == 'categoria' ? 1 : null,
                decoration: InputDecoration(
                    labelText: c.value, alignLabelWithHint: true),
              ),
              const SizedBox(height: 12),
              if (c.key == 'categoria')
                Wrap(spacing: 8, children: [
                  for (final cat in categorias)
                    ActionChip(
                        label: Text(cat),
                        onPressed: () => controles['categoria']!.text = cat),
                ]),
              if (c.key == 'categoria') const SizedBox(height: 12),
            ],
            SizedBox(
              width: double.infinity,
              height: 52,
              child: FilledButton(
                  onPressed: lendo ? null : salvar,
                  child: const Text('Salvar receita')),
            ),
          ]),
        ),
      );
}
