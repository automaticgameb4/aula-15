import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';

void main() {
  runApp(const BleSprintApp());
}

class BleSprintApp extends StatelessWidget {
  const BleSprintApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Painel BLE de Sprint',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        useMaterial3: true,
      ),
      home: const BleSprintPage(),
    );
  }
}

class DispositivoEncontrado {
  const DispositivoEncontrado({
    required this.nome,
    required this.id,
    required this.rssi,
    this.device,
  });

  final String nome;
  final String id;
  final int rssi;
  final BluetoothDevice? device;

  bool get simulado => device == null;
}

class BleSprintPage extends StatefulWidget {
  const BleSprintPage({super.key});

  @override
  State<BleSprintPage> createState() => _BleSprintPageState();
}

class _BleSprintPageState extends State<BleSprintPage> {
  final TextEditingController _comandoController =
      TextEditingController(text: 'LED_ON');

  final List<DispositivoEncontrado> _dispositivos = [];
  final List<String> _log = [];
  final List<BluetoothService> _servicos = [];

  StreamSubscription<BluetoothAdapterState>? _adapterSubscription;
  StreamSubscription<List<ScanResult>>? _scanSubscription;
  StreamSubscription<BluetoothConnectionState>? _connectionSubscription;
  StreamSubscription<List<int>>? _notifySubscription;

  BluetoothAdapterState _adapterState = BluetoothAdapterState.unknown;
  BluetoothDevice? _dispositivoConectado;
  BluetoothCharacteristic? _characteristicLeitura;
  BluetoothCharacteristic? _characteristicEscrita;

  bool _escaneando = false;
  bool _modoSimulado = false;
  String _status = 'Aguardando início.';

  @override
  void initState() {
    super.initState();

    _adapterSubscription = FlutterBluePlus.adapterState.listen((state) {
      if (!mounted) return;
      setState(() {
        _adapterState = state;
      });
    });

    _scanSubscription = FlutterBluePlus.scanResults.listen(_receberResultados);
  }

  Future<void> _pedirPermissoes() async {
    final statuses = await [
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.locationWhenInUse,
    ].request();

    final negadas = statuses.entries
        .where((entry) =>
            entry.value.isDenied || entry.value.isPermanentlyDenied)
        .map((entry) => entry.key.toString())
        .toList();

    if (negadas.isEmpty) {
      _registrar('Permissões concedidas ou não exigidas nesta versão.');
    } else {
      _registrar('Permissões pendentes: ${negadas.join(', ')}');
    }
  }

  Future<void> _iniciarScan() async {
    await _pedirPermissoes();
    await _notifySubscription?.cancel();
    await FlutterBluePlus.stopScan();

    setState(() {
      _modoSimulado = false;
      _escaneando = true;
      _status = 'Escaneando por 8 segundos...';
      _dispositivos.clear();
      _servicos.clear();
      _dispositivoConectado = null;
      _characteristicLeitura = null;
      _characteristicEscrita = null;
    });

    try {
      _registrar('Scan real iniciado.');
      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 8));
      await FlutterBluePlus.isScanning.where((value) => value == false).first;
      _registrar('Scan encerrado. Dispositivos encontrados: ${_dispositivos.length}.');
    } catch (error) {
      _registrar('Falha no scan: $error');
    } finally {
      if (mounted) {
        setState(() {
          _escaneando = false;
          _status = 'Scan finalizado.';
        });
      }
    }
  }

  Future<void> _pararScan() async {
    await FlutterBluePlus.stopScan();
    if (!mounted) return;
    setState(() {
      _escaneando = false;
      _status = 'Scan parado manualmente.';
    });
    _registrar('Scan parado pelo usuário.');
  }

  void _receberResultados(List<ScanResult> resultados) {
    if (!mounted || _modoSimulado) return;

    final atualizados = <String, DispositivoEncontrado>{
      for (final dispositivo in _dispositivos) dispositivo.id: dispositivo,
    };

    for (final resultado in resultados) {
      final device = resultado.device;
      final id = device.remoteId.toString();
      final nome = resultado.advertisementData.advName.isNotEmpty
          ? resultado.advertisementData.advName
          : device.platformName.isNotEmpty
              ? device.platformName
              : 'Sem nome';

      atualizados[id] = DispositivoEncontrado(
        nome: nome,
        id: id,
        rssi: resultado.rssi,
        device: device,
      );
    }

    final ordenados = atualizados.values.toList()
      ..sort((a, b) => b.rssi.compareTo(a.rssi));

    setState(() {
      _dispositivos
        ..clear()
        ..addAll(ordenados);
    });
  }

  void _usarModoSimulado() {
    FlutterBluePlus.stopScan();

    setState(() {
      _modoSimulado = true;
      _escaneando = false;
      _status = 'Modo simulado ativo.';
      _dispositivoConectado = null;
      _servicos.clear();
      _characteristicLeitura = null;
      _characteristicEscrita = null;
      _dispositivos
        ..clear()
        ..addAll(const [
          DispositivoEncontrado(
            nome: 'ESP32-Sala-Simulado',
            id: 'SIM-ESP32-001',
            rssi: -42,
          ),
          DispositivoEncontrado(
            nome: 'Sensor-Temperatura-Simulado',
            id: 'SIM-TEMP-002',
            rssi: -61,
          ),
        ]);
    });

    _registrar('Modo simulado pronto. Use-o se não houver hardware BLE.');
  }

  Future<void> _conectar(DispositivoEncontrado item) async {
    await FlutterBluePlus.stopScan();
    await _connectionSubscription?.cancel();
    await _notifySubscription?.cancel();

    if (item.simulado) {
      setState(() {
        _modoSimulado = true;
        _status = 'Conectado ao dispositivo simulado ${item.nome}.';
        _dispositivoConectado = null;
        _servicos.clear();
      });
      _registrar('Simulador conectado: ${item.nome}.');
      return;
    }

    final device = item.device!;

    setState(() {
      _status = 'Conectando a ${item.nome}...';
      _servicos.clear();
      _characteristicLeitura = null;
      _characteristicEscrita = null;
    });

    try {
      await device.connect(
        license: License.free,
        timeout: const Duration(seconds: 12),
      );

      _connectionSubscription = device.connectionState.listen((state) {
        if (!mounted) return;
        if (state == BluetoothConnectionState.disconnected) {
          setState(() {
            _status = 'Dispositivo desconectado.';
            _dispositivoConectado = null;
            _servicos.clear();
            _characteristicLeitura = null;
            _characteristicEscrita = null;
          });
          _registrar('Conexão encerrada.');
        }
      });

      final services = await device.discoverServices();
      BluetoothCharacteristic? leitura;
      BluetoothCharacteristic? escrita;

      for (final service in services) {
        for (final characteristic in service.characteristics) {
          if (leitura == null &&
              (characteristic.properties.read ||
                  characteristic.properties.notify ||
                  characteristic.properties.indicate)) {
            leitura = characteristic;
          }

          if (escrita == null &&
              (characteristic.properties.write ||
                  characteristic.properties.writeWithoutResponse)) {
            escrita = characteristic;
          }
        }
      }

      setState(() {
        _status = 'Conectado a ${item.nome}.';
        _dispositivoConectado = device;
        _servicos
          ..clear()
          ..addAll(services);
        _characteristicLeitura = leitura;
        _characteristicEscrita = escrita;
      });

      _registrar('Services encontrados: ${services.length}.');
      _registrar('Characteristic de leitura: ${leitura?.uuid ?? 'nenhuma'}.');
      _registrar('Characteristic de escrita: ${escrita?.uuid ?? 'nenhuma'}.');

      if (leitura != null &&
          (leitura.properties.notify || leitura.properties.indicate)) {
        await leitura.setNotifyValue(true);
        _notifySubscription = leitura.lastValueStream.listen((value) {
          if (value.isEmpty) return;
          _registrar('Notificação recebida: ${_formatarBytes(value)}');
        });
        _registrar('Notificações ativadas na characteristic ${leitura.uuid}.');
      }
    } catch (error) {
      setState(() {
        _status = 'Falha ao conectar.';
      });
      _registrar('Erro de conexao: $error');
    }
  }

  Future<void> _lerValor() async {
    if (_modoSimulado) {
      _registrar('Simulado leu: temperatura=25.4; bateria=88%.');
      return;
    }

    final characteristic = _characteristicLeitura;
    if (characteristic == null) {
      _registrar('Nenhuma characteristic com leitura/notify foi encontrada.');
      return;
    }

    try {
      final value = await characteristic.read();
      _registrar('Read ${characteristic.uuid}: ${_formatarBytes(value)}');
    } catch (error) {
      _registrar('Erro ao ler characteristic: $error');
    }
  }

  Future<void> _escreverValor() async {
    final comando = _comandoController.text.trim();
    if (comando.isEmpty) {
      _registrar('Digite um comando antes de escrever.');
      return;
    }

    if (_modoSimulado) {
      _registrar('Simulado recebeu comando: $comando');
      _registrar('Simulado respondeu: OK');
      return;
    }

    final characteristic = _characteristicEscrita;
    if (characteristic == null) {
      _registrar('Nenhuma characteristic com escrita foi encontrada.');
      return;
    }

    try {
      await characteristic.write(
        utf8.encode(comando),
        withoutResponse: characteristic.properties.writeWithoutResponse,
      );
      _registrar('Write ${characteristic.uuid}: $comando');
    } catch (error) {
      _registrar('Erro ao escrever characteristic: $error');
    }
  }

  Future<void> _desconectar() async {
    await _notifySubscription?.cancel();
    await _connectionSubscription?.cancel();
    await _dispositivoConectado?.disconnect();

    if (!mounted) return;
    setState(() {
      _status = 'Desconectado.';
      _dispositivoConectado = null;
      _servicos.clear();
      _characteristicLeitura = null;
      _characteristicEscrita = null;
      _modoSimulado = false;
    });
    _registrar('Desconectado pelo usuário.');
  }

  void _registrar(String mensagem) {
    if (!mounted) return;
    final horario = TimeOfDay.now().format(context);
    setState(() {
      _log.insert(0, '[$horario] $mensagem');
      if (_log.length > 40) {
        _log.removeLast();
      }
    });
  }

  String _formatarBytes(List<int> value) {
    if (value.isEmpty) return '[]';

    final texto = utf8.decode(value, allowMalformed: true).trim();
    final hex = value
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join(' ');

    if (texto.isEmpty) {
      return 'hex=[$hex]';
    }
    return 'texto="$texto"; hex=[$hex]';
  }

  @override
  void dispose() {
    _comandoController.dispose();
    _adapterSubscription?.cancel();
    _scanSubscription?.cancel();
    _connectionSubscription?.cancel();
    _notifySubscription?.cancel();
    FlutterBluePlus.stopScan();
    _dispositivoConectado?.disconnect();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final conectadoReal = _dispositivoConectado != null;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Painel BLE de Sprint'),
        actions: [
          IconButton(
            onPressed: conectadoReal || _modoSimulado ? _desconectar : null,
            icon: const Icon(Icons.link_off),
            tooltip: 'Desconectar',
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _StatusCard(
                adapterState: _adapterState,
                status: _status,
                modoSimulado: _modoSimulado,
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: _escaneando ? null : _iniciarScan,
                    icon: const Icon(Icons.bluetooth_searching),
                    label: const Text('Scan real'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _escaneando ? _pararScan : null,
                    icon: const Icon(Icons.stop),
                    label: const Text('Parar scan'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _usarModoSimulado,
                    icon: const Icon(Icons.science),
                    label: const Text('Modo simulado'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Expanded(
                flex: 2,
                child: _DeviceList(
                  dispositivos: _dispositivos,
                  onConnect: _conectar,
                ),
              ),
              const SizedBox(height: 12),
              _ServicesSummary(
                servicos: _servicos,
                characteristicLeitura: _characteristicLeitura,
                characteristicEscrita: _characteristicEscrita,
                modoSimulado: _modoSimulado,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _comandoController,
                decoration: const InputDecoration(
                  labelText: 'Comando para escrita',
                  hintText: 'Ex.: LED_ON',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: _modoSimulado || conectadoReal
                        ? _escreverValor
                        : null,
                    icon: const Icon(Icons.send),
                    label: const Text('Escrever'),
                  ),
                  OutlinedButton.icon(
                    onPressed:
                        _modoSimulado || conectadoReal ? _lerValor : null,
                    icon: const Icon(Icons.download),
                    label: const Text('Ler'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Expanded(
                flex: 2,
                child: _LogList(log: _log),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class BluetoothConnectionState {
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({
    required this.adapterState,
    required this.status,
    required this.modoSimulado,
  });

  final BluetoothAdapterState adapterState;
  final String status;
  final bool modoSimulado;

  @override
  Widget build(BuildContext context) {
    final color = modoSimulado
        ? Colors.orange
        : adapterState == BluetoothAdapterState.on
            ? Colors.green
            : Colors.red;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.bluetooth, color: color),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Adaptador: $adapterState'),
                  Text(status),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DeviceList extends StatelessWidget {
  const _DeviceList({
    required this.dispositivos,
    required this.onConnect,
  });

  final List<DispositivoEncontrado> dispositivos;
  final ValueChanged<DispositivoEncontrado> onConnect;

  @override
  Widget build(BuildContext context) {
    if (dispositivos.isEmpty) {
      return const Center(
        child: Text('Nenhum dispositivo ainda. Use scan real ou modo simulado.'),
      );
    }

    return ListView.separated(
      itemCount: dispositivos.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final item = dispositivos[index];
        return ListTile(
          leading: Icon(
            item.simulado ? Icons.science : Icons.bluetooth,
          ),
          title: Text(item.nome),
          subtitle: Text('${item.id} | RSSI ${item.rssi} dBm'),
          trailing: FilledButton(
            onPressed: () => onConnect(item),
            child: const Text('Conectar'),
          ),
        );
      },
    );
  }
}

class _ServicesSummary extends StatelessWidget {
  const _ServicesSummary({
    required this.servicos,
    required this.characteristicLeitura,
    required this.characteristicEscrita,
    required this.modoSimulado,
  });

  final List<BluetoothService> servicos;
  final BluetoothCharacteristic? characteristicLeitura;
  final BluetoothCharacteristic? characteristicEscrita;
  final bool modoSimulado;

  @override
  Widget build(BuildContext context) {
    if (modoSimulado) {
      return const Card(
        child: Padding(
          padding: EdgeInsets.all(12),
          child: Text(
            'Simulador: 1 serviço fictício, leitura de temperatura e escrita de comandos.',
          ),
        ),
      );
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Services encontrados: ${servicos.length}'),
            Text('Leitura/notify: ${characteristicLeitura?.uuid ?? 'nenhuma'}'),
            Text('Escrita: ${characteristicEscrita?.uuid ?? 'nenhuma'}'),
          ],
        ),
      ),
    );
  }
}

class _LogList extends StatelessWidget {
  const _LogList({required this.log});

  final List<String> log;

  @override
  Widget build(BuildContext context) {
    if (log.isEmpty) {
      return const Center(child: Text('O log de eventos aparecerá aqui.'));
    }

    return ListView.builder(
      itemCount: log.length,
      itemBuilder: (context, index) {
        return Text(log[index]);
      },
    );
  }
}