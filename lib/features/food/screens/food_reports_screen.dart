import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../../app/theme.dart';
import '../../../core/widgets/glass_panel.dart';
import '../components/food_shell.dart';
import '../models/food_models.dart';
import '../providers/food_providers.dart';

class FoodReportsScreen extends ConsumerStatefulWidget {
  const FoodReportsScreen({super.key, required this.isDeliveryCompany});

  final bool isDeliveryCompany;

  @override
  ConsumerState<FoodReportsScreen> createState() => _FoodReportsScreenState();
}

class _FoodReportsScreenState extends ConsumerState<FoodReportsScreen> {
  late DateTimeRange _range;
  List<FoodActivityReportRow> _rows = const [];
  bool _loading = true;
  bool _exporting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final today = DateUtils.dateOnly(DateTime.now());
    _range = DateTimeRange(
      start: today.subtract(const Duration(days: 29)),
      end: today,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final repo = ref.read(foodRepositoryProvider);
      final rows = widget.isDeliveryCompany
          ? await repo.getDeliveryActivityReport(
              from: _range.start,
              to: _range.end,
            )
          : await repo.getMerchantActivityReport(
              from: _range.start,
              to: _range.end,
            );
      if (!mounted) return;
      setState(() {
        _rows = rows;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  Future<void> _pickRange() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateUtils.dateOnly(DateTime.now()),
      initialDateRange: _range,
      helpText: 'Choose report dates',
    );
    if (picked == null) return;
    setState(() {
      _range = DateTimeRange(
        start: DateUtils.dateOnly(picked.start),
        end: DateUtils.dateOnly(picked.end),
      );
    });
    await _load();
  }

  int get _cancelled =>
      _rows.where((row) => row.status == OrderStatus.cancelled).length;

  int get _completed =>
      _rows.where((row) => row.status == OrderStatus.delivered).length;

  int get _orderValueEtb => _rows
      .where((row) => row.status != OrderStatus.cancelled)
      .fold(0, (total, row) => total + row.orderTotalEtb);

  int get _deliveryFeesEtb => _rows
      .where((row) => row.status != OrderStatus.cancelled)
      .fold(0, (total, row) => total + row.deliveryFeeEtb);

  Future<void> _downloadPdf() async {
    setState(() => _exporting = true);
    try {
      final doc = pw.Document();
      final dateFormat = DateFormat('yyyy-MM-dd');
      final title = widget.isDeliveryCompany
          ? 'Delivery company activity report'
          : 'Food merchant activity report';
      doc.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(32),
          build: (_) => [
            pw.Text(
              title,
              style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold),
            ),
            pw.SizedBox(height: 6),
            pw.Text(
              '${dateFormat.format(_range.start)} to ${dateFormat.format(_range.end)}',
            ),
            pw.SizedBox(height: 16),
            pw.Text(
              'Orders: ${_rows.length}    Completed: $_completed    Cancelled: $_cancelled',
            ),
            pw.Text('Non-cancelled order value: $_orderValueEtb ETB'),
            if (widget.isDeliveryCompany)
              pw.Text('Non-cancelled delivery fees: $_deliveryFeesEtb ETB'),
            pw.SizedBox(height: 16),
            pw.TableHelper.fromTextArray(
              headers: [
                'Date',
                'Order',
                if (widget.isDeliveryCompany) 'Restaurant',
                'Status',
                if (widget.isDeliveryCompany) 'Distance',
                if (widget.isDeliveryCompany) 'Fee',
                if (!widget.isDeliveryCompany) 'Order total',
              ],
              data: [
                for (final row in _rows)
                  [
                    dateFormat.format(row.createdAt.toLocal()),
                    row.orderId.substring(0, 8),
                    if (widget.isDeliveryCompany) row.merchantName,
                    row.status.name,
                    if (widget.isDeliveryCompany)
                      row.deliveryDistanceKm == null
                          ? '—'
                          : '${row.deliveryDistanceKm!.toStringAsFixed(1)} km',
                    if (widget.isDeliveryCompany) '${row.deliveryFeeEtb} ETB',
                    if (!widget.isDeliveryCompany) '${row.orderTotalEtb} ETB',
                  ],
              ],
              headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold),
              headerDecoration: const pw.BoxDecoration(
                color: PdfColors.grey300,
              ),
              cellPadding: const pw.EdgeInsets.all(5),
            ),
          ],
        ),
      );
      await Printing.sharePdf(
        bytes: await doc.save(),
        filename:
            'maekel-${widget.isDeliveryCompany ? 'delivery' : 'food'}-report-${_range.start.toIso8601String().substring(0, 10)}.pdf',
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Could not create PDF: $error')));
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dateFormat = DateFormat('MMM d, yyyy');
    return FoodShell(
      title: 'Reports',
      showBottomNav: false,
      child: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
              children: [
                Text(
                  widget.isDeliveryCompany
                      ? 'DELIVERY COMPANY ACTIVITY'
                      : 'RESTAURANT ACTIVITY',
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _pickRange,
                  icon: const Icon(Icons.calendar_month_outlined),
                  label: Text(
                    '${dateFormat.format(_range.start)} – ${dateFormat.format(_range.end)}',
                  ),
                ),
                const SizedBox(height: 12),
                if (_error != null)
                  GlassPanel(child: Text(_error!))
                else ...[
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _metric('Orders', '${_rows.length}'),
                      _metric('Completed', '$_completed'),
                      _metric('Cancelled', '$_cancelled'),
                      _metric(
                        widget.isDeliveryCompany
                            ? 'Delivery fees'
                            : 'Order value',
                        widget.isDeliveryCompany
                            ? '$_deliveryFeesEtb ETB'
                            : '$_orderValueEtb ETB',
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: _exporting ? null : _downloadPdf,
                    icon: const Icon(Icons.picture_as_pdf_outlined),
                    label: Text(_exporting ? 'Preparing PDF…' : 'Download PDF'),
                  ),
                  const SizedBox(height: 14),
                  if (_rows.isEmpty)
                    const GlassPanel(
                      child: Text('No orders in this date range.'),
                    )
                  else
                    for (final row in _rows)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: GlassPanel(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '#${row.orderId.substring(0, 8)} · ${row.status.name}',
                                style: Theme.of(context).textTheme.titleSmall,
                              ),
                              Text(
                                '${dateFormat.format(row.createdAt.toLocal())}${widget.isDeliveryCompany ? ' · ${row.merchantName}' : ''}',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                              Text(
                                widget.isDeliveryCompany
                                    ? '${row.deliveryFeeEtb} ETB delivery fee${row.deliveryDistanceKm == null ? '' : ' · ${row.deliveryDistanceKm!.toStringAsFixed(1)} km'}'
                                    : '${row.orderTotalEtb} ETB order total',
                                style: Theme.of(context).textTheme.bodyMedium,
                              ),
                            ],
                          ),
                        ),
                      ),
                ],
              ],
            ),
    );
  }

  Widget _metric(String label, String value) => SizedBox(
    width: 155,
    child: GlassPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 4),
          Text(
            value,
            style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(color: MaekelColors.food),
          ),
        ],
      ),
    ),
  );
}
