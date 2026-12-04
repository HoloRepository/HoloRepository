//
//  PatientsModel.swift
//
//
//  Created by Ng Xin Ning on 19/11/2026.
//

import Foundation
import Observation

/// Clinical data for the doctor's Patients, Imaging and Reports tabs, loaded from `MockDataService`
/// and the `ReportStore`. Holds only patients the signed-in doctor is authorised to see, and their records,
/// so all three tabs share one authorisation check and see the same report approvals.
@Observable
final class PatientsModel {
    private(set) var doctorId: String?
    private(set) var patients: [Patient] = []
    /// Studies of authorised patients, newest first.
    private(set) var allStudies: [Study] = []
    /// Reports of authorised patients, newest first, with saved approvals and edits.
    private(set) var allReports: [Report] = []
    private(set) var hasLoaded = false

    private var reportStore: (any ReportStore)?
    private var noteStore: (any NoteStore)?
    private var studiesByPatient: [String: [Study]] = [:]
    private var appointmentsByPatient: [String: [Appointment]] = [:]
    private var notesByPatient: [String: [ClinicalNote]] = [:]
    private var studyModelsByStudy: [String: StudyModel] = [:]

    /// Store arguments that are nil keep changes in memory (previews).
    func load(from service: MockDataService, reportStore: (any ReportStore)? = nil,
              noteStore: (any NoteStore)? = nil, doctorId: String?) {
        self.doctorId = doctorId
        let reportStore = reportStore ?? LocalReportStore.inMemory(baseReports: service.reports)
        self.reportStore = reportStore
        let noteStore = noteStore ?? LocalNoteStore.inMemory()
        self.noteStore = noteStore
        // Authorisation is the first filter: nothing else in the tab can see other patients.
        patients = service.patients
            .filter { patient in doctorId.map { patient.authorisedDoctorIds.contains($0) } ?? false }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        let allowedIds = Set(patients.map(\.id))
        allStudies = service.studies
            .filter { allowedIds.contains($0.patientId) }
            .sorted { $0.date > $1.date }
        studiesByPatient = Dictionary(grouping: allStudies, by: \.patientId)
        let allowedStudyIds = Set(allStudies.map(\.id))
        studyModelsByStudy = Dictionary(
            service.studyModels.filter { allowedStudyIds.contains($0.studyId) }.map { ($0.studyId, $0) },
            uniquingKeysWith: { first, _ in first })
        allReports = reportStore.allReports()
            .filter { allowedIds.contains($0.patientId) }
            .sorted { $0.createdAt > $1.createdAt }
        appointmentsByPatient = Dictionary(grouping: service.appointments.filter { allowedIds.contains($0.patientId) },
                                           by: \.patientId)
            .mapValues { $0.sorted { $0.date > $1.date } }
        notesByPatient = Dictionary(grouping: noteStore.allNotes().filter { allowedIds.contains($0.patientId) },
                                    by: \.patientId)
            .mapValues { $0.sorted { $0.createdAt > $1.createdAt } }
        hasLoaded = true
    }

    func patient(id: String) -> Patient? {
        patients.first { $0.id == id }
    }

    /// Newest first.
    func studies(for patientId: String) -> [Study] {
        studiesByPatient[patientId] ?? []
    }

    func latestStudy(for patientId: String) -> Study? {
        studies(for: patientId).first
    }

    /// Newest first.
    func reports(for patientId: String) -> [Report] {
        allReports.filter { $0.patientId == patientId }
    }

    func report(id: String) -> Report? {
        allReports.first { $0.id == id }
    }

    /// Newest first.
    func appointments(for patientId: String) -> [Appointment] {
        appointmentsByPatient[patientId] ?? []
    }

    /// Clinicians' notes, newest first.
    func notes(for patientId: String) -> [ClinicalNote] {
        notesByPatient[patientId] ?? []
    }

    /// Saves a note on an authorised patient.
    func addNote(_ text: String, patientId: String, author: String, at date: Date = .now) throws {
        guard patient(id: patientId) != nil else { return }
        let note = ClinicalNote(id: "note-\(UUID().uuidString)", patientId: patientId, text: text,
                                createdAt: date, author: author)
        try noteStore?.save(note)
        notesByPatient[patientId, default: []].insert(note, at: 0)
    }

    // MARK: Report review

    /// Creates an empty draft report (Requires review, no findings) for a study, to be written by the clinician.
    /// No AI: AI-generated drafts arrive in March.
    func createDraftReport(studyId: String, at date: Date = .now) throws -> Report? {
        guard let study = study(id: studyId) else { return nil }
        let report = Report(id: "r-draft-\(UUID().uuidString)", patientId: study.patientId, studyId: study.id,
                            title: "\(study.shortName) report", summary: "Draft report, not yet written.",
                            createdAt: date, verificationState: .requiresReview, approvedForPatient: false,
                            findings: [], impression: "", recommendations: "", patientSummary: "",
                            approvedBy: nil, approvedAt: nil)
        try save(report)
        return report
    }

    /// Approves a report for the patient and saves it.
    func approveReport(id: String, by approver: String, at date: Date = .now) throws {
        guard let report = report(id: id) else { return }
        try save(report.approved(by: approver, at: date))
    }

    /// Saves edited finding texts (keyed by finding id) and patient summary.
    func editReport(id: String, findingTexts: [String: String], patientSummary: String) throws {
        guard let report = report(id: id) else { return }
        try save(report.edited(findingTexts: findingTexts, patientSummary: patientSummary))
    }

    private func save(_ report: Report) throws {
        try reportStore?.save(report)
        if let index = allReports.firstIndex(where: { $0.id == report.id }) {
            allReports[index] = report
        } else {
            allReports.insert(report, at: 0)
        }
    }

    func study(id: String) -> Study? {
        allStudies.first { $0.id == id }
    }

    /// The study's 3D model. Every study should have one; nil means the mock data is incomplete.
    func studyModel(for studyId: String) -> StudyModel? {
        studyModelsByStudy[studyId]
    }

    /// Loaded with the mock data for the demo doctor, for previews.
    static func demo() -> PatientsModel {
        let model = PatientsModel()
        let service = MockDataService()
        model.load(from: service, doctorId: service.doctorUser.id)
        return model
    }
}
